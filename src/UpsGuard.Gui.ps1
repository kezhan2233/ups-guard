#Requires -Version 5.1
<#
.SYNOPSIS
    UpsGuard 桌面版（托盘软件）—— 把笔记本电池当 UPS，市电断开后自动关机。

.DESCRIPTION
    双击 Start-UpsGuard.cmd 即可启动；常驻托盘，右键可开关、演练、查看日志。
    核心逻辑复用 UpsGuard.Core.ps1，与命令行版完全一致。

.PARAMETER ConfigPath
    配置文件路径，默认项目根目录 config.json。

.PARAMETER SelfTest
    不开界面，只把当前电源状态写进 logs\gui-selftest.txt 后退出（无头验证用）。

.PARAMETER RenderPreview
    把界面离屏渲染成 PNG（不弹窗），用于截图 / 检查布局。
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$SelfTest,
    [string]$RenderPreview,
    [switch]$PreviewAlert,
    [int]$Benchmark = 0,
    [switch]$AutoStart,
    [switch]$PreviewActive
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# DPI 感知 + 托盘图标句柄释放（v2.1.6）
if (-not ('UpsGuard.Native' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace UpsGuard
{
    public static class Native
    {
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);
    }
}
'@
}
try { [void][UpsGuard.Native]::SetProcessDPIAware() } catch { }

. (Join-Path $PSScriptRoot 'UpsGuard.Core.ps1')

if (-not $ConfigPath) { $ConfigPath = Join-Path $Script:UgRoot 'config.json' }

$script:Config  = Get-UgConfig -Path $ConfigPath
$script:Runtime = New-UgRuntime -Config $script:Config -LogPath (Resolve-UgPath -Path $script:Config.LogFile)
$script:Exiting = $false
$script:DrillUntil = $null
$script:DrillCfg = $null
$script:LastStep = [datetime]::MinValue
$script:LastLogView = [datetime]::MinValue

# ============================================================
#  无头自检
# ============================================================
if ($SelfTest) {
    $snap = Get-UgPower
    $lines = @(
        "version      : $($Script:UgVersion)"
        "ac_status    : $($snap.AcDescription)"
        "on_battery   : $($snap.OnBattery)"
        "battery_pct  : $(Format-UgPercent $snap.Percent)"
        "charging     : $($snap.Charging)"
        "has_battery  : $($snap.HasBattery)"
        "life         : $(Format-UgLife $snap.LifeSeconds)"
        "config_path  : $ConfigPath"
        "log_path     : $($script:Runtime.LogPath)"
        "delay        : $($script:Config.DelayBeforeShutdownSeconds)"
        "action       : $($script:Config.Action)"
    )
    $outFile = Join-Path $Script:UgRoot 'logs\gui-selftest.txt'
    $dir = Split-Path -Parent $outFile
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllLines($outFile, $lines, (New-Object System.Text.UTF8Encoding($false)))
    exit 0
}

# ============================================================
#  开机自启（HKCU Run）
# ============================================================
$script:RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$script:RunName = 'UpsGuard'

function Get-UgAutoStart {
    try { return [bool](Get-ItemProperty -Path $script:RunKey -Name $script:RunName -ErrorAction Stop) } catch { return $false }
}
function Set-UgAutoStart {
    param([bool]$Enable)
    try {
        if ($Enable) {
            $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $PSScriptRoot 'UpsGuard.Gui.ps1')
            Set-ItemProperty -Path $script:RunKey -Name $script:RunName -Value $cmd
        } else {
            Remove-ItemProperty -Path $script:RunKey -Name $script:RunName -ErrorAction SilentlyContinue
        }
        return $true
    } catch { return $false }
}

# ============================================================
#  托盘图标（按电量画一个电池）
# ============================================================
function New-UgTrayIcon {
    param([int]$Percent = 100, [bool]$OnBattery = $false)

    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)

    $bodyColor = [System.Drawing.Color]::FromArgb(46, 160, 67)
    if ($OnBattery) { $bodyColor = [System.Drawing.Color]::FromArgb(230, 150, 40) }
    if ($Percent -ge 0 -and $Percent -le 20) { $bodyColor = [System.Drawing.Color]::FromArgb(214, 69, 65) }
    elseif ($Percent -ge 0 -and $Percent -le 40) { $bodyColor = [System.Drawing.Color]::FromArgb(230, 150, 40) }

    $pen = New-Object System.Drawing.Pen $bodyColor, 2
    $g.DrawRectangle($pen, 5, 9, 19, 14)
    $brush = New-Object System.Drawing.SolidBrush $bodyColor
    $g.FillRectangle($brush, 24, 14, 3, 4)

    $fillPct = if ($Percent -lt 0) { 100 } else { $Percent }
    $w = [int](15 * ([Math]::Max(0, [Math]::Min(100, $fillPct)) / 100.0))
    if ($w -gt 0) { $g.FillRectangle($brush, 8, 12, $w, 8) }

    $g.Dispose(); $pen.Dispose(); $brush.Dispose()
    $hIcon = $bmp.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($hIcon)
    return @{ Icon = $icon; Bitmap = $bmp; Handle = $hIcon }
}

# ============================================================
#  界面
# ============================================================
[System.Windows.Forms.Application]::EnableVisualStyles()

$fontName = 'Microsoft YaHei UI'
$fTitle   = New-Object System.Drawing.Font $fontName, 16, ([System.Drawing.FontStyle]::Bold)
$fSub     = New-Object System.Drawing.Font $fontName, 8.5
$fCaption = New-Object System.Drawing.Font $fontName, 8
$fValue   = New-Object System.Drawing.Font $fontName, 12, ([System.Drawing.FontStyle]::Bold)
$fNormal  = New-Object System.Drawing.Font $fontName, 9
$fMono    = New-Object System.Drawing.Font 'Consolas', 8.5

$form = New-Object System.Windows.Forms.Form
$form.Text = 'UpsGuard'
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
$form.AutoScaleDimensions = New-Object System.Drawing.SizeF 96, 96
$form.ClientSize = New-Object System.Drawing.Size 560, 676
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$form.MaximizeBox = $false
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.BackColor = [System.Drawing.Color]::White
$form.Font = $fNormal

# ---- 标题 ----
$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'UpsGuard'
$lblTitle.Font = $fTitle
$lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(28, 32, 38)
$lblTitle.AutoSize = $true
$lblTitle.Location = New-Object System.Drawing.Point 20, 14
$form.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = '把笔记本电池当作 UPS · 市电断开后自动关机'
$lblSub.Font = $fSub
$lblSub.ForeColor = [System.Drawing.Color]::FromArgb(120, 128, 140)
$lblSub.AutoSize = $true
$lblSub.Location = New-Object System.Drawing.Point 22, 46
$form.Controls.Add($lblSub)

$lblVersion = New-Object System.Windows.Forms.Label
$lblVersion.Text = "v$($Script:UgVersion)"
$lblVersion.Font = $fCaption
$lblVersion.ForeColor = [System.Drawing.Color]::FromArgb(160, 166, 176)
$lblVersion.AutoSize = $true
$lblVersion.Location = New-Object System.Drawing.Point 505, 22
$form.Controls.Add($lblVersion)

# ---- 状态卡片 ----
$card = New-Object System.Windows.Forms.Panel
$card.Location = New-Object System.Drawing.Point 20, 60
$card.Size = New-Object System.Drawing.Size 520, 92
$card.BackColor = [System.Drawing.Color]::FromArgb(247, 248, 250)
$form.Controls.Add($card)

$accent = New-Object System.Windows.Forms.Panel
$accent.Location = New-Object System.Drawing.Point 0, 0
$accent.Size = New-Object System.Drawing.Size 4, 92
$accent.BackColor = [System.Drawing.Color]::FromArgb(46, 160, 67)
$card.Controls.Add($accent)

function New-CardLabel {
    param($Parent, [string]$Text, [int]$X, [int]$Y, $Font, [System.Drawing.Color]$Color)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Font = $Font
    $l.ForeColor = $Color
    $l.AutoSize = $true
    $l.Location = New-Object System.Drawing.Point $X, $Y
    $Parent.Controls.Add($l)
    return $l
}

$gray  = [System.Drawing.Color]::FromArgb(130, 138, 150)
$dark  = [System.Drawing.Color]::FromArgb(28, 32, 38)
$green = [System.Drawing.Color]::FromArgb(46, 160, 67)
$red   = [System.Drawing.Color]::FromArgb(214, 69, 65)

New-CardLabel -Parent $card -Text '市电状态' -X 18 -Y 8 -Font $fCaption -Color $gray | Out-Null
$lblAc = New-CardLabel -Parent $card -Text '读取中…' -X 18 -Y 22 -Font $fValue -Color $dark

New-CardLabel -Parent $card -Text '电池电量' -X 278 -Y 8 -Font $fCaption -Color $gray | Out-Null
$lblPct = New-CardLabel -Parent $card -Text '--' -X 278 -Y 22 -Font $fValue -Color $dark

New-CardLabel -Parent $card -Text '预计续航' -X 18 -Y 50 -Font $fCaption -Color $gray | Out-Null
$lblLife = New-CardLabel -Parent $card -Text '未知' -X 18 -Y 64 -Font $fNormal -Color $dark

New-CardLabel -Parent $card -Text '守护状态' -X 278 -Y 50 -Font $fCaption -Color $gray | Out-Null
$lblState = New-CardLabel -Parent $card -Text '启动中' -X 278 -Y 64 -Font $fNormal -Color $dark

# ---- 倒计时横幅 ----
$banner = New-Object System.Windows.Forms.Panel
$banner.Location = New-Object System.Drawing.Point 20, 154
$banner.Size = New-Object System.Drawing.Size 520, 42
$banner.BackColor = [System.Drawing.Color]::FromArgb(255, 244, 229)
$banner.Visible = $false
$form.Controls.Add($banner)

$lblCountdown = New-Object System.Windows.Forms.Label
$lblCountdown.Text = '市电已断开'
$lblCountdown.Font = New-Object System.Drawing.Font $fontName, 9.5, ([System.Drawing.FontStyle]::Bold)
$lblCountdown.ForeColor = [System.Drawing.Color]::FromArgb(150, 90, 15)
$lblCountdown.AutoSize = $true
$lblCountdown.Location = New-Object System.Drawing.Point 14, 11
$banner.Controls.Add($lblCountdown)

$btnCancelNow = New-Object System.Windows.Forms.Button
$btnCancelNow.Text = '立即取消'
$btnCancelNow.Font = $fNormal
$btnCancelNow.Size = New-Object System.Drawing.Size 90, 26
$btnCancelNow.Location = New-Object System.Drawing.Point 416, 7
$btnCancelNow.FlatStyle = [System.Windows.Forms.FlatStyle]::System
$banner.Controls.Add($btnCancelNow)

# ---- 设置 ----
$grp = New-Object System.Windows.Forms.GroupBox
$grp.Text = ' 策略设置 '
$grp.Font = $fNormal
$grp.Location = New-Object System.Drawing.Point 20, 204
$grp.Size = New-Object System.Drawing.Size 520, 190
$form.Controls.Add($grp)

function New-Field {
    param($Parent, [string]$Text, [int]$X, [int]$Y)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Font = $fNormal
    $l.ForeColor = $dark
    $l.AutoSize = $true
    $l.Location = New-Object System.Drawing.Point $X, $Y
    $Parent.Controls.Add($l)
}

function New-Number($Parent, [int]$X, [int]$Y, [int]$Min, [int]$Max, [int]$Val, [string]$Unit, [int]$UnitX) {
    $n = New-Object System.Windows.Forms.NumericUpDown
    $n.Location = New-Object System.Drawing.Point $X, $Y
    $n.Size = New-Object System.Drawing.Size 76, 24
    $n.Minimum = $Min
    $n.Maximum = $Max
    $n.Value = $Val
    $n.Font = $fNormal
    $n.TextAlign = [System.Windows.Forms.HorizontalAlignment]::Right
    $Parent.Controls.Add($n)
    if ($Unit) {
        $u = New-Object System.Windows.Forms.Label
        $u.Text = $Unit
        $u.Font = $fNormal
        $u.AutoSize = $true
        $u.ForeColor = $gray
        $u.Location = New-Object System.Drawing.Point $UnitX, ($Y + 4)
        $Parent.Controls.Add($u)
    }
    return $n
}

New-Field -Parent $grp -Text '断电后宽限期(秒)' -X 18 -Y 30
$numDelay = New-Number $grp 130 26 10 3600 ([int]$script:Config.DelayBeforeShutdownSeconds) '' 0

New-Field -Parent $grp -Text '关机倒计时(秒)' -X 18 -Y 62
$numCountdown = New-Number $grp 130 58 0 300 ([int]$script:Config.ShutdownCountdownSeconds) '' 0

New-Field -Parent $grp -Text '低电量阈值(%)' -X 18 -Y 94
$numThreshold = New-Number $grp 130 90 1 80 ([int]$script:Config.BatteryThresholdPercent) '' 0

New-Field -Parent $grp -Text '轮询间隔(秒)' -X 340 -Y 30
$numPoll = New-Number $grp 424 26 1 60 ([int]$script:Config.PollIntervalSeconds) '' 0

New-Field -Parent $grp -Text '断电动作' -X 340 -Y 62
$cboAction = New-Object System.Windows.Forms.ComboBox
$cboAction.Location = New-Object System.Drawing.Point 424, 58
$cboAction.Size = New-Object System.Drawing.Size 76, 24
$cboAction.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cboAction.Font = $fNormal
[void]$cboAction.Items.Add('关机')
[void]$cboAction.Items.Add('休眠')
$cboAction.SelectedIndex = if ($script:Config.Action -eq 'Hibernate') { 1 } else { 0 }
$grp.Controls.Add($cboAction)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.AutoPopDelay = 12000
$tip.SetToolTip($numDelay,     '市电断开后等待多少秒才开始关机。这段时间来电会自动取消。')
$tip.SetToolTip($numCountdown, '调用 shutdown 时给系统的倒计时，期间可以跑 shutdown /a 撤销。')
$tip.SetToolTip($numThreshold, '电池电量低于该值时不等宽限期，立刻执行动作。')
$tip.SetToolTip($numPoll,      '多久检测一次电源状态。5 秒足够，越小越灵敏但越费电。')

$chkForce = New-Object System.Windows.Forms.CheckBox
$chkForce.Text = '关机时强制结束阻塞程序（可能丢失未保存内容）'
$chkForce.Font = $fNormal
$chkForce.AutoSize = $true
$chkForce.Location = New-Object System.Drawing.Point 20, 120
$chkForce.Checked = [bool]$script:Config.ForceCloseApps
$grp.Controls.Add($chkForce)

$chkAwake = New-Object System.Windows.Forms.CheckBox
$chkAwake.Text = '断电期间保持系统唤醒，确保关机动作能执行'
$chkAwake.Font = $fNormal
$chkAwake.AutoSize = $true
$chkAwake.Location = New-Object System.Drawing.Point 20, 142
$chkAwake.Checked = [bool]$script:Config.KeepAwakeWhileOnBattery
$grp.Controls.Add($chkAwake)

$chkNotify = New-Object System.Windows.Forms.CheckBox
$chkNotify.Text = '弹出桌面通知'
$chkNotify.Font = $fNormal
$chkNotify.AutoSize = $true
$chkNotify.Location = New-Object System.Drawing.Point 20, 163
$chkNotify.Checked = [bool]$script:Config.Notify
$grp.Controls.Add($chkNotify)

# ---- 系统与启动 ----
$grpSys = New-Object System.Windows.Forms.GroupBox
$grpSys.Text = ' 系统与启动（改电源策略需管理员） '
$grpSys.Font = $fNormal
$grpSys.Location = New-Object System.Drawing.Point 20, 402
$grpSys.Size = New-Object System.Drawing.Size 520, 100
$form.Controls.Add($grpSys)

$chkSleepGuard = New-Object System.Windows.Forms.CheckBox
$chkSleepGuard.Text = '勾选=电池供电时禁用睡眠/休眠（推荐，防无人值守睡死）'
$chkSleepGuard.Font = $fNormal
$chkSleepGuard.AutoSize = $true
$chkSleepGuard.Location = New-Object System.Drawing.Point 20, 20
$chkSleepGuard.Checked = [bool]$script:Config.ManageSleepSettings
$tip.SetToolTip($chkSleepGuard, '勾选后把「电池供电时的待机/休眠超时」写成 0（从不）；取消勾选会还原首次修改前备份的原值。')
$grpSys.Controls.Add($chkSleepGuard)

$chkNoHibernate = New-Object System.Windows.Forms.CheckBox
$chkNoHibernate.Text = '勾选=禁用系统休眠（省 hiberfil.sys，与"休眠"动作冲突）'
$chkNoHibernate.Font = $fNormal
$chkNoHibernate.AutoSize = $true
$chkNoHibernate.Location = New-Object System.Drawing.Point 20, 44
$chkNoHibernate.Checked = [bool]$script:Config.DisableHibernate
$tip.SetToolTip($chkNoHibernate, '勾选执行 powercfg /h off 并删除 C:\hiberfil.sys；取消勾选会 powercfg /h on 还原。')
$grpSys.Controls.Add($chkNoHibernate)

$chkAuto = New-Object System.Windows.Forms.CheckBox
$chkAuto.Text = '勾选=开机自动启动（登录后驻留托盘）'
$chkAuto.Font = $fNormal
$chkAuto.AutoSize = $true
$chkAuto.Location = New-Object System.Drawing.Point 20, 68
$chkAuto.Checked = (Get-UgAutoStart)
$tip.SetToolTip($chkAuto, '写 HKCU\Software\Microsoft\Windows\CurrentVersion\Run，登录后自动拉起托盘程序，不需要管理员。')
$grpSys.Controls.Add($chkAuto)

$btnApplyPower = New-Object System.Windows.Forms.Button
$btnApplyPower.Text = '应用电源策略'
$btnApplyPower.Font = $fNormal
$btnApplyPower.Size = New-Object System.Drawing.Size 106, 26
$btnApplyPower.Location = New-Object System.Drawing.Point 398, 64
$btnApplyPower.FlatStyle = [System.Windows.Forms.FlatStyle]::System
$grpSys.Controls.Add($btnApplyPower)
$tip.SetToolTip($btnApplyPower, '把上面的睡眠/休眠开关真正写进系统电源计划，会弹 UAC 要管理员权限。')

# ---- 日志 ----
$lblLogTitle = New-Object System.Windows.Forms.Label
$lblLogTitle.Text = '最近日志'
$lblLogTitle.Font = $fCaption
$lblLogTitle.ForeColor = $gray
$lblLogTitle.AutoSize = $true
$lblLogTitle.Location = New-Object System.Drawing.Point 22, 510
$form.Controls.Add($lblLogTitle)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point 20, 526
$txtLog.Size = New-Object System.Drawing.Size 520, 80
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$txtLog.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 252)
$txtLog.ForeColor = [System.Drawing.Color]::FromArgb(90, 96, 106)
$txtLog.Font = $fMono
$txtLog.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$form.Controls.Add($txtLog)

# ---- 按钮 ----
function New-Button($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [bool]$Primary) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Font = $fNormal
    $b.Size = New-Object System.Drawing.Size $W, 34
    $b.Location = New-Object System.Drawing.Point $X, $Y
    if ($Primary) {
        $b.BackColor = [System.Drawing.Color]::FromArgb(46, 160, 67)
        $b.ForeColor = [System.Drawing.Color]::White
        $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $b.FlatAppearance.BorderSize = 0
    } else {
        $b.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    }
    $Parent.Controls.Add($b)
    return $b
}

$btnSave    = New-Button $form '保存并应用' 20 614 120 $true
$btnDrill   = New-Button $form '演练 25 秒' 150 614 110 $false
$btnOpenLog = New-Button $form '打开日志' 270 614 100 $false
$btnHide    = New-Button $form '最小化到托盘' 380 614 160 $false

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = '提示：关闭窗口 = 最小化到托盘；退出请用托盘右键菜单。'
$lblHint.Font = $fCaption
$lblHint.ForeColor = [System.Drawing.Color]::FromArgb(160, 166, 176)
$lblHint.AutoSize = $true
$lblHint.Location = New-Object System.Drawing.Point 20, 654
$form.Controls.Add($lblHint)

# ============================================================
#  托盘
# ============================================================
$tray = New-Object System.Windows.Forms.NotifyIcon
$script:TrayData = $null
$script:TrayKey = ''
function Set-UgTrayIcon {
    param([int]$Percent, [bool]$OnBattery)
    $bucket = if ($Percent -lt 0) { -1 } elseif ($Percent -le 20) { 0 } elseif ($Percent -le 40) { 1 } else { 2 }
    $key = '{0}|{1}' -f $bucket, $OnBattery
    if ($key -eq $script:TrayKey) { return }
    $script:TrayKey = $key
    $data = New-UgTrayIcon -Percent $Percent -OnBattery $OnBattery
    $old = $script:TrayData
    $tray.Icon = $data.Icon
    $script:TrayData = $data
    if ($old) {
        try { [void][UpsGuard.Native]::DestroyIcon($old.Handle) } catch { }
        try { $old.Icon.Dispose() } catch { }
        try { $old.Bitmap.Dispose() } catch { }
    }
}
Set-UgTrayIcon -Percent 100 -OnBattery $false
$tray.Text = 'UpsGuard'
$tray.Visible = $false

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miShow = $menu.Items.Add('显示状态面板')
$miNull1 = $menu.Items.Add('-')
$miDrill = $menu.Items.Add('演练（模拟断电）')
$miCancel = $menu.Items.Add('取消本次自动关机')
$miNull2 = $menu.Items.Add('-')
$miAuto = $menu.Items.Add('开机自动启动')
$miAuto.CheckOnClick = $true
$miAuto.Checked = (Get-UgAutoStart)
$miLog = $menu.Items.Add('打开日志')
$miNull3 = $menu.Items.Add('-')
$miExit = $menu.Items.Add('退出')
$tray.ContextMenuStrip = $menu

# ============================================================
#  界面刷新
# ============================================================
function Update-UgUi {
    $rt = $script:Runtime
    $snap = $rt.LastSnapshot
    if ($null -eq $snap) { return }

    $lblAc.Text  = $snap.AcDescription
    $lblPct.Text = Format-UgPercent $snap.Percent
    $lblLife.Text = Format-UgLife $snap.LifeSeconds

    if ($snap.OnBattery) {
        $lblAc.ForeColor = $red
        $accent.BackColor = $red
    } else {
        $lblAc.ForeColor = $green
        $accent.BackColor = $green
    }

    $stateText = '监控中'
    $stateColor = $green
    if (-not $rt.GuardActive) {
        $stateText = '系统级守护在运行'
        $stateColor = [System.Drawing.Color]::FromArgb(200, 120, 20)
    } elseif ($rt.Suppressed) {
        $stateText = '本次已取消'; $stateColor = $gray
    } elseif ($rt.ShutdownIssued) {
        $stateText = '关闭中…'; $stateColor = $red
    } elseif ($snap.OnBattery) {
        $stateText = '倒计时中'; $stateColor = [System.Drawing.Color]::FromArgb(200, 120, 20)
    }
    $lblState.Text = $stateText
    $lblState.ForeColor = $stateColor

    # 横幅（常驻显示，避免布局跳动）
    $banner.BackColor = [System.Drawing.Color]::FromArgb(243, 245, 248)
    $lblCountdown.ForeColor = [System.Drawing.Color]::FromArgb(110, 118, 130)
    $btnCancelNow.Enabled = $false

    if ($snap.OnBattery -and $rt.ShutdownIssued) {
        $banner.BackColor = [System.Drawing.Color]::FromArgb(255, 235, 235)
        $lblCountdown.ForeColor = [System.Drawing.Color]::FromArgb(170, 50, 45)
        if ($rt.HibernateIssued) {
            $lblCountdown.Text = '已发出休眠命令（立即执行，无法撤销）'
            $btnCancelNow.Enabled = $false
        } else {
            $lblCountdown.Text = '已发出关机命令，恢复市电可自动撤销'
            $btnCancelNow.Enabled = $true
        }
    } elseif ($snap.OnBattery -and $rt.Suppressed) {
        $lblCountdown.Text = '本次断电已取消自动关机（市电恢复后重新武装）'
    } elseif ($snap.OnBattery -and $null -ne $rt.CountdownRemaining) {
        $banner.BackColor = [System.Drawing.Color]::FromArgb(255, 244, 229)
        $lblCountdown.ForeColor = [System.Drawing.Color]::FromArgb(150, 90, 15)
        $actionWord = if ($script:Config.Action -eq 'Hibernate') { '休眠' } else { '关机' }
        $lblCountdown.Text = ('市电已断开，还有 {0} 秒执行自动{1}' -f $rt.CountdownRemaining, $actionWord)
        $btnCancelNow.Enabled = $true
    } elseif ($snap.OnBattery) {
        $banner.BackColor = [System.Drawing.Color]::FromArgb(255, 244, 229)
        $lblCountdown.ForeColor = [System.Drawing.Color]::FromArgb(150, 90, 15)
        $lblCountdown.Text = if (-not $rt.GuardActive) { '市电已断开 · 由系统级守护处理（可点右侧取消）' } else { '市电已断开，正在切换电池供电…' }
        if (-not $rt.GuardActive) { $btnCancelNow.Enabled = $true }
    } elseif (-not $rt.GuardActive) {
        $lblCountdown.Text = '另一个守护（计划任务）正在后台运行 · 本窗口仅显示状态'
    } else {
        $lblCountdown.Text = ('市电正常，正在监控（宽限期 {0} 秒）' -f $script:Config.DelayBeforeShutdownSeconds)
    }
    $banner.Visible = $true

    # 托盘提示与图标（随电量/市电状态重绘，v2.1.6）
    $trayText = 'UpsGuard · {0} · 电量 {1}' -f $snap.AcDescription, (Format-UgPercent $snap.Percent)
    if ($trayText.Length -gt 63) { $trayText = $trayText.Substring(0, 63) }
    $tray.Text = $trayText
    Set-UgTrayIcon -Percent $snap.Percent -OnBattery $snap.OnBattery
    $miCancel.Enabled = ($snap.OnBattery -and -not $rt.Suppressed)
}

function Update-UgLogView {
    try {
        if (Test-Path -LiteralPath $script:Runtime.LogPath) {
            $tail = Get-Content -LiteralPath $script:Runtime.LogPath -Tail 6 -Encoding UTF8
            $txtLog.Text = ($tail -join "`r`n")
            $txtLog.SelectionStart = $txtLog.Text.Length
            $txtLog.ScrollToCaret()
        }
    } catch { }
}

function Show-UgBalloon {
    param([string]$Title, [string]$Text, [string]$Kind = 'Info')
    if (-not $script:Config.Notify) { return }
    $icon = [System.Windows.Forms.ToolTipIcon]::Info
    if ($Kind -eq 'Warn')  { $icon = [System.Windows.Forms.ToolTipIcon]::Warning }
    if ($Kind -eq 'Error') { $icon = [System.Windows.Forms.ToolTipIcon]::Error }
    try { $tray.ShowBalloonTip(6000, $Title, $Text, $icon) } catch { }
}

# 配置热加载后把控件同步成磁盘配置（v2.1.6）
function Sync-UgUiFromConfig {
    $numDelay.Value     = [Math]::Max($numDelay.Minimum,     [Math]::Min($numDelay.Maximum,     [int]$script:Config.DelayBeforeShutdownSeconds))
    $numCountdown.Value = [Math]::Max($numCountdown.Minimum, [Math]::Min($numCountdown.Maximum, [int]$script:Config.ShutdownCountdownSeconds))
    $numThreshold.Value = [Math]::Max($numThreshold.Minimum, [Math]::Min($numThreshold.Maximum, [int]$script:Config.BatteryThresholdPercent))
    $numPoll.Value      = [Math]::Max($numPoll.Minimum,      [Math]::Min($numPoll.Maximum,      [int]$script:Config.PollIntervalSeconds))
    $cboAction.SelectedIndex = if ($script:Config.Action -eq 'Hibernate') { 1 } else { 0 }
    $chkForce.Checked       = [bool]$script:Config.ForceCloseApps
    $chkAwake.Checked       = [bool]$script:Config.KeepAwakeWhileOnBattery
    $chkNotify.Checked      = [bool]$script:Config.Notify
    $chkSleepGuard.Checked  = [bool]$script:Config.ManageSleepSettings
    $chkNoHibernate.Checked = [bool]$script:Config.DisableHibernate
}

# 取消请求：本进程在守护就直接置位；否则写 flag 交给真正的守护（v2.1.6）
function Request-UgCancel {
    if ($script:Runtime.GuardActive) {
        $script:Runtime.CancelRequested = $true
    } else {
        try { Set-Content -LiteralPath (Join-Path $Script:UgRoot 'cancel.flag') -Value ((Get-Date).ToString('s')) -Encoding ASCII } catch { }
    }
}

# ============================================================
#  定时器：驱动核心状态机
# ============================================================
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.add_Tick({
    $now = Get-Date

    # 取消请求：Cancel-UpsGuard.cmd / 只显示窗口 都写 cancel.flag，托盘守护也要消费（v2.1.6）
    $flagFile = Join-Path $Script:UgRoot 'cancel.flag'
    if ($script:Runtime.GuardActive -and (Test-Path -LiteralPath $flagFile)) {
        Remove-Item -LiteralPath $flagFile -Force -ErrorAction SilentlyContinue
        $script:Runtime.CancelRequested = $true
    }
    # 配置热加载：另一个窗口保存后写 config.dirty，守护中的本窗口重读并同步界面
    $dirtyFile = Join-Path $Script:UgRoot 'config.dirty'
    if ($script:Runtime.GuardActive -and (Test-Path -LiteralPath $dirtyFile)) {
        Remove-Item -LiteralPath $dirtyFile -Force -ErrorAction SilentlyContinue
        $script:Config = Get-UgConfig -Path $ConfigPath
        Sync-UgUiFromConfig
    }

    # 演练计时结束 -> 恢复真实状态
    if ($script:DrillUntil -and $now -gt $script:DrillUntil) {
        $script:DrillUntil = $null
        $script:DrillCfg = $null
        $script:Runtime.Simulate = $false
        $script:Runtime.DryRun = $false
        $script:Runtime.OnBatterySince = $null
        $script:Runtime.ShutdownIssued = $false
        $script:Runtime.CountdownRemaining = $null
        Show-UgBalloon -Title 'UpsGuard 演练结束' -Text '已恢复真实电源状态监控。'
    }

    $cfg = $script:Config
    if ($script:DrillCfg) { $cfg = $script:DrillCfg }

    if (-not $script:Runtime.GuardActive) {
        # 已有别的守护实例：本窗口只负责显示，不做任何动作
        try { $script:Runtime.LastSnapshot = Get-UgPower } catch { }
        Update-UgUi
        if (($now - $script:LastLogView).TotalSeconds -ge 5) { $script:LastLogView = $now; Update-UgLogView }
        return
    }

    $poll = [int]$cfg.PollIntervalSeconds
    if ($poll -lt 1) { $poll = 1 }

    if (($now - $script:LastStep).TotalSeconds -ge $poll) {
        $script:LastStep = $now
        $events = Step-UgGuard -Runtime $script:Runtime -Config $cfg
        foreach ($e in $events) {
            switch ($e.Type) {
                'AcLost'     { Show-UgBalloon -Title 'UpsGuard：市电中断' -Text ('已切换到电池供电，{0} 秒后自动关机。' -f $e.Delay) -Kind Warn }
                'AcRestored' { Show-UgBalloon -Title 'UpsGuard' -Text '市电已恢复，已取消自动关机。' }
                'Shutdown'   { Show-UgBalloon -Title 'UpsGuard' -Text ('触发自动关机（{0}）' -f $e.Reason) -Kind Error }
                'Cancelled'  { Show-UgBalloon -Title 'UpsGuard' -Text '已取消本次自动关机。' }
            }
        }
        # 演练时用倒数显示，避免没收到计数事件时横幅不刷新
        if ($script:DrillCfg -and $null -ne $script:Runtime.OnBatterySince) {
            $elapsed = [int][Math]::Floor(($now - $script:Runtime.OnBatterySince).TotalSeconds)
            $script:Runtime.CountdownRemaining = [Math]::Max(0, [int]$script:DrillCfg.DelayBeforeShutdownSeconds - $elapsed)
        }
    }

    Update-UgUi
    if (($now - $script:LastLogView).TotalSeconds -ge 5) { $script:LastLogView = $now; Update-UgLogView }
})

# ============================================================
#  事件绑定
# ============================================================
$btnSave.add_Click({
    $script:Config.DelayBeforeShutdownSeconds = [int]$numDelay.Value
    $script:Config.ShutdownCountdownSeconds   = [int]$numCountdown.Value
    $script:Config.BatteryThresholdPercent    = [int]$numThreshold.Value
    $script:Config.PollIntervalSeconds        = [int]$numPoll.Value
    $script:Config.Action                     = if ($cboAction.SelectedIndex -eq 1) { 'Hibernate' } else { 'Shutdown' }
    $script:Config.ForceCloseApps             = $chkForce.Checked
    $script:Config.KeepAwakeWhileOnBattery    = $chkAwake.Checked
    $script:Config.Notify                     = $chkNotify.Checked

    # 休眠被关掉时，"休眠"动作就没意义了，自动退回关机
    if ($chkNoHibernate.Checked -and $script:Config.Action -eq 'Hibernate') {
        [System.Windows.Forms.MessageBox]::Show(
            '你勾选了“彻底关闭系统休眠”，但断电动作还设成了“休眠”。已自动改为“关机”。',
            'UpsGuard') | Out-Null
        $cboAction.SelectedIndex = 0
        $script:Config.Action = 'Shutdown'
    }

    $powerChanged = ([bool]$script:Config.ManageSleepSettings -ne $chkSleepGuard.Checked) -or
                    ([bool]$script:Config.DisableHibernate -ne $chkNoHibernate.Checked)
    $script:Config.ManageSleepSettings = $chkSleepGuard.Checked
    $script:Config.DisableHibernate    = $chkNoHibernate.Checked

    # 合并磁盘上的 PowerBackup*：提权子进程可能刚写入备份值，内存旧值不得覆盖（v2.1.6）
    try {
        $disk = Get-UgConfig -Path $ConfigPath
        foreach ($k in @('PowerBackupStandbyAC','PowerBackupStandbyDC','PowerBackupHibIdleAC','PowerBackupHibIdleDC','PowerBackupHibEnabled')) {
            $script:Config[$k] = $disk[$k]
        }
    } catch { }

    try {
        Save-UgConfig -Config $script:Config -Path $ConfigPath
        # 通知可能存在的另一个守护（SYSTEM 计划任务）热加载新配置
        try { Set-Content -LiteralPath (Join-Path $Script:UgRoot 'config.dirty') -Value ((Get-Date).ToString('s')) -Encoding ASCII -ErrorAction SilentlyContinue } catch { }
        [void](Set-UgAutoStart -Enable $chkAuto.Checked)
        $miAuto.Checked = $chkAuto.Checked
        Write-UgLog -Message ('配置已更新：宽限期 {0}s / 倒计时 {1}s / 阈值 {2}% / 动作 {3}' -f `
            $script:Config.DelayBeforeShutdownSeconds, $script:Config.ShutdownCountdownSeconds, `
            $script:Config.BatteryThresholdPercent, $script:Config.Action) -Path $script:Runtime.LogPath
        Show-UgBalloon -Title 'UpsGuard' -Text '配置已保存并生效。'
        Update-UgLogView
    } catch {
        [System.Windows.Forms.MessageBox]::Show("保存失败：$($_.Exception.Message)", 'UpsGuard') | Out-Null
        return
    }

    if ($powerChanged) { Invoke-UgPowerApply }
})

# 以管理员身份执行电源策略（UAC 弹窗由系统负责）
function Invoke-UgPowerApply {
    param([switch]$Restore)
    $cli = Join-Path $PSScriptRoot 'UpsGuard.Cli.ps1'
    $argList = @(
        '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
        '-File', ('"{0}"' -f $cli),
        '-ConfigPath', ('"{0}"' -f $ConfigPath)
    )
    if ($Restore) { $argList += '-PowerRestore' } else { $argList += '-PowerApply' }

    try {
        $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs -PassThru -Wait
        if ($proc.ExitCode -eq 0) {
            # 提权子进程已把备份值写进 config.json：回读同步，防止下次保存用内存旧值覆盖（v2.1.6）
            try { $script:Config = Get-UgConfig -Path $ConfigPath; Sync-UgUiFromConfig } catch { }
            Show-UgBalloon -Title 'UpsGuard' -Text '系统电源策略已应用。'
        } else {
            [System.Windows.Forms.MessageBox]::Show(
                "电源策略应用失败（退出码 $($proc.ExitCode)）。`r`n可以右键「以管理员身份运行」 Apply-PowerPolicy.cmd 重试。",
                'UpsGuard') | Out-Null
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show(
            "未能提权：$($_.Exception.Message)`r`n请右键「以管理员身份运行」 Apply-PowerPolicy.cmd。",
            'UpsGuard') | Out-Null
    }
    Update-UgLogView
}

$btnApplyPower.add_Click({ Invoke-UgPowerApply })

$btnDrill.add_Click({
    Start-UgDrill
})

function Start-UgDrill {
    $drill = @{}
    foreach ($k in $script:Config.Keys) { $drill[$k] = $script:Config[$k] }
    $drill.DelayBeforeShutdownSeconds = 15
    $drill.ShutdownCountdownSeconds   = 10
    $drill.BatteryThresholdPercent    = 0
    $drill.PollIntervalSeconds        = 1

    $script:DrillCfg = $drill
    $script:DrillUntil = (Get-Date).AddSeconds(25)
    $script:Runtime.Simulate = $true
    $script:Runtime.DryRun = $true
    $script:Runtime.OnBatterySince = $null
    $script:Runtime.ShutdownIssued = $false
    $script:Runtime.Suppressed = $false
    $script:LastStep = [datetime]::MinValue

    Show-UgBalloon -Title 'UpsGuard 演练' -Text '模拟市电断开，15 秒后触发（演练不会真正关机）。' -Kind Warn
}

$btnCancelNow.add_Click({ Request-UgCancel })

$btnOpenLog.add_Click({
    if (Test-Path -LiteralPath $script:Runtime.LogPath) {
        Start-Process notepad.exe -ArgumentList ('"{0}"' -f $script:Runtime.LogPath)
    } else {
        [System.Windows.Forms.MessageBox]::Show('还没有日志文件。', 'UpsGuard') | Out-Null
    }
})

$btnHide.add_Click({ $form.Hide() })

$miShow.add_Click({
    $form.Show()
    $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
    $form.Activate()
})
$miDrill.add_Click({ Start-UgDrill })
$miCancel.add_Click({ Request-UgCancel })
$miLog.add_Click({ if (Test-Path -LiteralPath $script:Runtime.LogPath) { Start-Process notepad.exe -ArgumentList ('"{0}"' -f $script:Runtime.LogPath) } })
$miAuto.add_Click({
    [void](Set-UgAutoStart -Enable $miAuto.Checked)
    $chkAuto.Checked = $miAuto.Checked
})
$miExit.add_Click({
    $script:Exiting = $true
    $timer.Stop()
    $tray.Visible = $false
    $form.Close()
})
$tray.add_DoubleClick({
    $form.Show()
    $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
    $form.Activate()
})

$form.add_FormClosing({
    param($sender, $e)
    # 系统关机/注销/任务管理器结束必须放行，否则本窗口会变成"阻止关机的应用"（v2.1.6）
    $systemClose = $e.CloseReason -in @(
        [System.Windows.Forms.CloseReason]::WindowsShutDown,
        [System.Windows.Forms.CloseReason]::TaskManagerClosing,
        [System.Windows.Forms.CloseReason]::ApplicationExitCall)
    if (-not $script:Exiting -and -not $systemClose) {
        $e.Cancel = $true
        $form.Hide()
        Show-UgBalloon -Title 'UpsGuard' -Text '已最小化到托盘，守护仍在运行。'
    } else {
        $script:Exiting = $true
    }
})

# ============================================================
#  启动
# ============================================================
Initialize-UgRuntime -Config $script:Config -Runtime $script:Runtime
if (-not $script:Runtime.GuardActive) {
    Show-UgBalloon -Title 'UpsGuard' -Text '检测到另一个实例已在守护，本窗口仅用于修改配置。' -Kind Warn
    # 只显示模式无法本地演练（状态机不在本进程），禁用并说明（v2.1.6）
    $btnDrill.Enabled = $false
    $miDrill.Enabled = $false
    $tip.SetToolTip($btnDrill, '当前由系统级守护负责，本窗口仅显示。如需演练请先卸载计划任务，或用 Test-UpsGuard.cmd。')
}

# 托盘模式下开机自启（由 Switch-To-TrayMode.cmd 传入）
if ($AutoStart) {
    [void](Set-UgAutoStart -Enable $true)
    $chkAuto.Checked = $true
    $miAuto.Checked = $true
}

# 首次立即取一次状态
$script:Runtime.LastSnapshot = Get-UgPower
$script:LastStep = Get-Date
Update-UgUi
Update-UgLogView

# ---- 资源占用基准测试（离屏跑 N 秒后自报内存/CPU）----
if ($Benchmark -gt 0) {
    $form.ShowInTaskbar = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $form.Location = New-Object System.Drawing.Point -3000, -3000
    $form.Show()
    $timer.Start()

    $proc = [System.Diagnostics.Process]::GetCurrentProcess()
    $cpu0 = $proc.TotalProcessorTime
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $peak = 0
    while ($sw.Elapsed.TotalSeconds -lt $Benchmark) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 200
        if ($proc.WorkingSet64 -gt $peak) { $peak = $proc.WorkingSet64 }
    }
    $sw.Stop()
    $cpu1 = $proc.TotalProcessorTime
    $proc.Refresh()

    $lines = @(
        "benchmark_seconds : $Benchmark"
        "working_set_mb    : $([math]::Round($proc.WorkingSet64 / 1MB, 1))"
        "peak_ws_mb        : $([math]::Round($peak / 1MB, 1))"
        "private_mb        : $([math]::Round($proc.PrivateMemorySize64 / 1MB, 1))"
        "cpu_seconds       : $([math]::Round(($cpu1 - $cpu0).TotalSeconds, 2))"
        "cpu_percent       : $([math]::Round((($cpu1 - $cpu0).TotalSeconds / $Benchmark) * 100, 2))"
        "threads           : $($proc.Threads.Count)"
        "handles           : $($proc.HandleCount)"
    )
    $outFile = Join-Path $Script:UgRoot 'logs\benchmark-gui.txt'
    $dir = Split-Path -Parent $outFile
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllLines($outFile, $lines, (New-Object System.Text.UTF8Encoding($false)))
    $timer.Stop()
    $script:Exiting = $true
    $form.Close()
    exit 0
}

# ---- 离屏渲染（截图用，不弹窗）----
if ($RenderPreview) {
    if ($PreviewActive) {
        # 截图用：假装自己是守护进程，避免文档截图里出现“只显示”状态
        $script:Runtime.GuardActive = $true
        $script:Runtime.ExternalGuard = $false
        Update-UgUi
    }
    if ($PreviewAlert) {
        $script:Runtime.LastSnapshot.OnBattery     = $true
        $script:Runtime.LastSnapshot.AcDescription = '电池供电'
        $script:Runtime.LastSnapshot.Percent       = 78
        $script:Runtime.CountdownRemaining         = 81
        $script:Runtime.Suppressed                 = $false
        $script:Runtime.ShutdownIssued             = $false
        Update-UgUi
    }
    $form.ShowInTaskbar = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $form.Location = New-Object System.Drawing.Point -3000, -3000
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Application]::DoEvents()
    $bmpShot = New-Object System.Drawing.Bitmap $form.Width, $form.Height
    $rectShot = New-Object System.Drawing.Rectangle 0, 0, $form.Width, $form.Height
    $form.DrawToBitmap($bmpShot, $rectShot)
    $bmpShot.Save($RenderPreview, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmpShot.Dispose()
    $script:Exiting = $true
    $form.Close()
    Write-Host "preview saved: $RenderPreview"
    exit 0
}

$tray.Visible = $true
$timer.Start()
[System.Windows.Forms.Application]::Run($form)

# ---- 收尾 ----
$timer.Stop()
$timer.Dispose()
try { $tray.Visible = $false; $tray.Dispose() } catch { }
if ($script:TrayData) {
    try { [void][UpsGuard.Native]::DestroyIcon($script:TrayData.Handle) } catch { }
    try { $script:TrayData.Icon.Dispose() } catch { }
    try { $script:TrayData.Bitmap.Dispose() } catch { }
}
Close-UgRuntime -Runtime $script:Runtime
