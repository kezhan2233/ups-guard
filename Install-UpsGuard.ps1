#Requires -Version 5.1
<#
.SYNOPSIS
    安装 / 卸载 UpsGuard 命令行版的开机计划任务。

.DESCRIPTION
    把 src\UpsGuard.Cli.ps1 注册成计划任务，实现“开机即守护、无窗口、无需登录”。

    普通双击入口是 Install-UpsGuard.cmd：它用隐藏窗口拉起本脚本，
    所以不会留下黑窗口，只弹对话框。

    流程（-Mode System）：
      1. 弹出说明窗（为什么需要管理员 / 点“是”之后会发生什么 / 不想给权限怎么办）；
      2. 点“是”→ UAC → 选“是”；
      3. 提权子进程完成注册并启动，父进程回读任务真实状态，弹一个结果窗。

.PARAMETER Mode
    System（默认，开机启动 / SYSTEM 身份 / 未登录也生效 / 需管理员）
    User          （登录时启动 / 当前用户 / 不需要管理员 / 登录瞬间闪窗口）

.PARAMETER Uninstall
    卸载任务并结束正在运行的守护进程。

.PARAMETER DryRun
    只打印将要注册的任务定义，不做任何更改（无需管理员）。

.PARAMETER NoPrompt
    跳过说明窗，直接尝试提权（供提权子进程使用）。

.PARAMETER Quiet
    不输出控制台文字、不弹任何窗口（供提权子进程使用）。

.PARAMETER Silent
    用对话框汇报结果（替代控制台文字），供隐藏窗口启动时使用。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-UpsGuard.ps1 -DryRun
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-UpsGuard.ps1 -Silent
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-UpsGuard.ps1 -Mode User
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-UpsGuard.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [ValidateSet('System', 'User')][string]$Mode = 'System',
    [switch]$Uninstall,
    [switch]$DryRun,
    [switch]$NoPrompt,
    [switch]$Quiet,
    [switch]$Silent
)

$ErrorActionPreference = 'Stop'
$TaskName = 'UpsGuard'

# ============================================================
#  输出通道
# ============================================================
function Write-UgOut {
    param([string]$Text, [string]$Color = 'Gray')
    if ($Quiet -or $Silent) { return }
    Write-Host $Text -ForegroundColor $Color
}

function Show-UgDialog {
    param(
        [string]$Message,
        [string]$Title = 'UpsGuard',
        [string]$Buttons = 'OK',
        [string]$Icon = 'Information'
    )
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    Add-Type -AssemblyName System.Drawing | Out-Null

    # 透明置顶的 owner：否则 MessageBox 可能弹到别的窗口后面，用户根本看不见
    $owner = New-Object System.Windows.Forms.Form
    $owner.Text = $Title
    $owner.ShowInTaskbar = $false
    $owner.TopMost = $true
    $owner.Opacity = 0
    $owner.Width = 1
    $owner.Height = 1
    $owner.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $owner.Location = New-Object System.Drawing.Point -3200, -3200
    $owner.Show()
    $owner.Activate()
    try {
        return [System.Windows.Forms.MessageBox]::Show(
            $owner, $Message, $Title,
            [System.Windows.Forms.MessageBoxButtons]$Buttons,
            [System.Windows.Forms.MessageBoxIcon]$Icon)
    } finally {
        $owner.Close()
        $owner.Dispose()
    }
}

$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdmin   = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$scriptPath = Join-Path $PSScriptRoot 'src\UpsGuard.Cli.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) {
    $m = "找不到主脚本：`r`n$scriptPath`r`n`r`n请确认 ups-guard 目录完整，不要单独移动本安装脚本。"
    if ($Silent) { [void](Show-UgDialog -Message $m -Title 'UpsGuard 安装失败' -Icon 'Error') }
    else { Write-Host $m -ForegroundColor Red }
    exit 1
}

# ============================================================
#  任务定义（DryRun / 真实注册共用）
# ============================================================
$arg = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $scriptPath
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $PSScriptRoot

# 关键：AllowStartIfOnBatteries + DontStopIfGoingOnBatteries
# 否则系统一拔电源就会把任务停掉，守护直接失效。
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1)

if ($Mode -eq 'System') {
    $trigger      = New-ScheduledTaskTrigger -AtStartup
    $principalObj = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $triggerText  = '开机时启动（AtStartup）'
    $idText       = 'SYSTEM（ServiceAccount，最高权限）'
} else {
    $user         = "$env:USERDOMAIN\$env:USERNAME"
    $trigger      = New-ScheduledTaskTrigger -AtLogOn -User $user
    $principalObj = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $triggerText  = "登录时启动（AtLogOn，$user）"
    $idText       = "$user（Interactive，最高权限）"
}

# ============================================================
#  仅预览
# ============================================================
if ($DryRun) {
    $unlimited = ([string]$settings.ExecutionTimeLimit) -eq 'PT0S'
    Write-Host ''
    Write-Host '  UpsGuard 计划任务定义（预览，未做任何更改）' -ForegroundColor Cyan
    Write-Host '  ------------------------------------------------------------'
    Write-Host ("  任务名     : {0}" -f $TaskName)
    Write-Host ("  触发器     : {0}" -f $triggerText)
    Write-Host ("  运行身份   : {0}" -f $idText)
    Write-Host ("  执行程序   : powershell.exe")
    Write-Host ("  参数       : {0}" -f $arg)
    Write-Host ("  工作目录   : {0}" -f $PSScriptRoot)
    Write-Host ("  设置       : 允许用电池启动={0} / 切电池后停止={1} / 不限时长={2} / 失败重启 3 次" -f `
        (-not $settings.DisallowStartIfOnBatteries), $settings.StopIfGoingOnBatteries, $unlimited)
    Write-Host ("  当前权限   : 管理员={0}" -f $isAdmin)
    Write-Host ("  是否已存在 : {0}" -f [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue))
    Write-Host '  ------------------------------------------------------------'
    if ($isAdmin) { Write-Host '  当前已是管理员，可直接执行不带 -DryRun 的安装。' -ForegroundColor Green }
    else { Write-Host '  注册任务需要管理员权限：双击 Install-UpsGuard.cmd（先弹说明再请求 UAC）。' -ForegroundColor Yellow }
    Write-Host ''
    return
}

# ============================================================
#  需要提权：先告知，再请求
# ============================================================
if (-not $isAdmin) {
    if (-not $NoPrompt) {
        $what = if ($Uninstall) {
            '删除 UpsGuard 的计划任务，并结束正在运行的守护进程'
        } else {
            "把守护脚本注册成「$triggerText」的计划任务`r`n  运行身份：$idText"
        }
        $msg = @"
UpsGuard 需要管理员权限才能继续。

要做什么？
  $what
  这属于系统级更改，必须管理员权限。

点「是」之后会发生什么？
  1. Windows 弹出 UAC 窗口；
  2. 在 UAC 里选「是」；
  3. 自动完成，然后弹出结果提示。

不想给管理员权限？
  · 改用「仅登录后运行」：Install-UpsGuard.ps1 -Mode User
    （不需要管理员，但开机到登录之间没有保护）
  · 或用托盘版 Start-UpsGuard.cmd，在界面里勾「开机自动启动」
"@
        $answer = Show-UgDialog -Message $msg -Title 'UpsGuard · 需要管理员权限' -Buttons 'YesNo' -Icon 'Information'
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
            Write-UgOut '已取消安装，未做任何更改。' 'Yellow'
            if ($Silent) { [void](Show-UgDialog -Message '已取消，未做任何更改。' -Title 'UpsGuard') }
            exit 1
        }
    }

    Write-UgOut '正在请求管理员权限（UAC）…' 'Yellow'

    $argList = @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
                 '-File', ('"{0}"' -f $PSCommandPath),
                 '-Mode', $Mode, '-NoPrompt', '-Quiet')
    if ($Uninstall) { $argList += '-Uninstall' }

    # 提权子进程会把它看到的真实任务状态写进这个文件（它能读到 SYSTEM 任务）
    $resultPath = Join-Path $PSScriptRoot 'logs\install-result.json'
    Remove-Item -LiteralPath $resultPath -Force -ErrorAction SilentlyContinue

    $exitCode = 1
    $cancelled = $false
    try {
        $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs -PassThru -Wait
        $exitCode = $proc.ExitCode
    } catch {
        $cancelled = $true
    }

    # 标准用户读不到 SYSTEM 主体注册的计划任务，所以不能用 Get-ScheduledTask 判成败
    $res = $null
    if (Test-Path -LiteralPath $resultPath) {
        try { $res = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $res = $null }
    }

    if ($cancelled) {
        $summary = "已取消：没有获得管理员权限，未做任何更改。`r`n`r`n需要守护的话可以：`r`n· 双击 Install-UpsGuard.cmd 重试，并在 UAC 里选「是」`r`n· 或改用托盘版并在界面里勾「开机自动启动」"
        $icon = 'Warning'
    } elseif ($res -and $res.ok -and $Uninstall) {
        $summary = "已卸载。`r`n`r`n计划任务 $TaskName 已删除，守护进程已结束。"
        $icon = 'Information'
    } elseif ($res -and $res.ok) {
        $summary = @"
安装完成。

任务名   : $($res.task)
状态     : $($res.state)
触发器   : $($res.trigger)
运行身份 : $($res.identity)
上次运行 : $($res.lastRun)
上次结果 : $($res.lastResult)

守护已经在后台运行（无窗口、无托盘图标，SYSTEM 身份），
锁屏、未登录时同样生效 —— 这是设计如此，不是没运行。

⚠ 以 SYSTEM 注册的任务，普通用户用 Get-ScheduledTask 看不到，
  属正常现象，不代表没装上。

查看状态：双击 Status-UpsGuard.cmd
日志     ：$PSScriptRoot\logs\upsguard.log
卸载     ：双击 Uninstall-UpsGuard.cmd
"@
        $icon = 'Information'
    } elseif ($res) {
        $summary = "安装失败。`r`n`r`n$($res.error)`r`n`r`n排查日志：$PSScriptRoot\logs\install.log"
        $icon = 'Error'
    } else {
        $summary = "安装未完成（提权进程退出码：$exitCode，且没有留下结果文件）。`r`n`r`n排查日志：$PSScriptRoot\logs\install.log`r`n也可以用 Status-UpsGuard.cmd 复查守护是否真的在跑。"
        $icon = 'Error'
    }

    Write-UgOut $summary 'Cyan'
    if ($Silent) { [void](Show-UgDialog -Message $summary -Title 'UpsGuard' -Icon $icon) }

    if ($summary -like '安装完成*' -or $summary -like '已卸载*') { exit 0 }
    exit 1
}

# ============================================================
#  已是管理员：真正执行
# ============================================================
$installLog = Join-Path $PSScriptRoot 'logs\install.log'
$script:ResultPath = Join-Path $PSScriptRoot 'logs\install-result.json'
$logDir = Split-Path -Parent $installLog
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }

$logLine = {
    param($m)
    try {
        [IO.File]::AppendAllText($installLog, ('[{0}] {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $m) + "`r`n",
            (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

function Write-UgResult {
    param([hashtable]$Data)
    try { ($Data | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $script:ResultPath -Encoding UTF8 } catch { }
}

if ($Uninstall) {
    & $logLine "uninstall  mode=$Mode  admin=$isAdmin"

    # 先停任务，SYSTEM 守护才会真正退出（直接删任务可能留下孤儿进程）
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null } catch { }
    Start-Sleep -Milliseconds 500

    $oneError = $null
    $taskExists = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
    if (-not $taskExists) {
        # 任务本就不存在 = 目标状态已达成，不算失败（v2.1.6）
        Write-UgOut "计划任务 $TaskName 不存在（可能已卸载），无需删除" 'Yellow'
        & $logLine 'task not present (already uninstalled)'
    } else {
        try {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
            Write-UgOut "已删除计划任务 $TaskName" 'Green'
            & $logLine 'task removed'
        } catch {
            $oneError = $_.Exception.Message
            Write-UgOut "删除计划任务失败：$oneError" 'Yellow'
            & $logLine ('task remove failed: ' + $oneError)
        }
    }

    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match '-File.*src\\UpsGuard\.Cli\.ps1' } |
        ForEach-Object {
            try { Stop-Process -Id $_.ProcessId -Force; Write-UgOut "已结束进程 $($_.ProcessId)" 'Green' } catch { }
        }

    Write-UgResult @{
        ok     = [string]::IsNullOrEmpty($oneError)
        action = 'uninstall'
        task   = $TaskName
        error  = $oneError
        time   = (Get-Date).ToString('s')
    }
    Write-UgOut '卸载完成。' 'Green'
    exit 0
}

& $logLine "install    mode=$Mode  admin=$isAdmin"
try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principalObj -Settings $settings `
        -Description 'UpsGuard：市电断开后自动关机' -Force | Out-Null
    & $logLine 'task registered'
} catch {
    & $logLine ('register failed: ' + $_.Exception.Message)
    Write-UgResult @{ ok = $false; action = 'install'; task = $TaskName; error = $_.Exception.Message; time = (Get-Date).ToString('s') }
    Write-UgOut ("注册计划任务失败：" + $_.Exception.Message) 'Red'
    exit 1
}

Write-UgOut ''
Write-UgOut "已注册计划任务：$TaskName（模式：$Mode）" 'Green'

try {
    Start-ScheduledTask -TaskName $TaskName
    & $logLine 'task started'
} catch {
    & $logLine ('start failed: ' + $_.Exception.Message)
    Write-UgOut ("启动任务失败：" + $_.Exception.Message) 'Yellow'
}

Start-Sleep -Seconds 2

# 提权进程能读到 SYSTEM 任务，把真实状态交给父进程，避免标准用户误判“没装上”
$stateTxt = '未知'
$lastRun = '未知'
$lastRes = '未知'
try {
    $stateTxt = [string](Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop).State
    $ti = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction Stop
    $lastRun = [string]$ti.LastRunTime
    $lastRes = [string]$ti.LastTaskResult
} catch {
    & $logLine ('read back failed: ' + $_.Exception.Message)
}

Write-UgResult @{
    ok         = $true
    action     = 'install'
    mode       = $Mode
    task       = $TaskName
    state      = $stateTxt
    trigger    = $triggerText
    identity   = $idText
    lastRun    = $lastRun
    lastResult = $lastRes
    time       = (Get-Date).ToString('s')
}

Write-UgOut ("状态：{0}   上次运行：{1}   结果：{2}" -f $stateTxt, $lastRun, $lastRes) 'Cyan'
exit 0
