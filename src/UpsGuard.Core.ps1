#Requires -Version 5.1
<#
    UpsGuard.Core.ps1 —— 核心引擎（被 Cli / Gui 共用，通过 dot-source 加载）

    只做四件事：
      1. 读电源状态（kernel32!GetSystemPowerStatus）
      2. 跑状态机（Step-UgGuard：市电断开 -> 宽限期 -> 关机）
      3. 读写配置 / 记日志 / 弹通知
      4. 单实例保护

    不包含任何 UI，也不包含任何循环 —— 循环由调用方决定
    （Cli 用 Start-Sleep，Gui 用 WinForms 定时器），这样同一套逻辑可以被单元测试。
#>

$Script:UgVersion  = '2.1.6'
$Script:UgRoot     = if ($PSScriptRoot) { Split-Path -Parent $PSScriptRoot } else { (Get-Location).Path }
$Script:UgSrcDir   = if ($PSScriptRoot) { $PSScriptRoot } else { Join-Path $Script:UgRoot 'src' }
$Script:UgMutexName = 'Global\UpsGuard_SingleInstance'

$Script:UgDefaults = [ordered]@{
    PollIntervalSeconds        = 5
    DelayBeforeShutdownSeconds = 120
    ShutdownCountdownSeconds   = 30
    BatteryThresholdPercent    = 20
    Action                     = 'Shutdown'
    ForceCloseApps             = $true
    Notify                     = $true
    KeepAwakeWhileOnBattery    = $true
    AutoStart                  = $false
    SilentStart                = $true
    ManageSleepSettings        = $false
    DisableHibernate           = $false
    PowerBackupStandbyAC       = -1
    PowerBackupStandbyDC       = -1
    PowerBackupHibIdleAC       = -1
    PowerBackupHibIdleDC       = -1
    PowerBackupHibEnabled      = -1
    DryRun                     = $false
    LogFile                    = 'logs\upsguard.log'
    LogMaxSizeKB               = 2048
}

# ============================================================
#  原生接口
# ============================================================
if (-not ('UpsGuard.Power' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace UpsGuard
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct SYSTEM_POWER_STATUS
    {
        public byte ACLineStatus;        // 0=电池 1=市电 255=未知
        public byte BatteryFlag;         // 1高 2低 4临界 8充电中 128无电池 255未知
        public byte BatteryLifePercent;  // 255=未知
        public byte SystemStatusFlag;
        public uint BatteryLifeTime;     // 秒，0xFFFFFFFF=未知
        public uint BatteryFullLifeTime;
    }

    public class PowerInfo
    {
        public int  ACLineStatus;
        public int  BatteryPercent;
        public bool HasBattery;
        public bool IsCharging;
        public bool IsLow;
        public bool IsCritical;
        public int  BatteryLifeSeconds;
    }

    public static class Power
    {
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS status);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern uint SetThreadExecutionState(uint flags);

        public static PowerInfo GetStatus()
        {
            SYSTEM_POWER_STATUS s;
            if (!GetSystemPowerStatus(out s)) return null;

            PowerInfo p = new PowerInfo();
            p.ACLineStatus       = (int)s.ACLineStatus;
            p.BatteryPercent     = (s.BatteryLifePercent == 255) ? -1 : (int)s.BatteryLifePercent;
            p.HasBattery         = ((s.BatteryFlag & 128) == 0) && (s.BatteryFlag != 255);
            p.IsCharging         = (s.BatteryFlag & 8) != 0;
            p.IsLow              = (s.BatteryFlag & 2) != 0;
            p.IsCritical         = (s.BatteryFlag & 4) != 0;
            p.BatteryLifeSeconds = (s.BatteryLifeTime == 0xFFFFFFFFu) ? -1 : (int)s.BatteryLifeTime;
            return p;
        }
    }
}
'@ -ErrorAction Stop
}

$Script:ES_CONTINUOUS      = [uint32]2147483648   # 0x80000000
$Script:ES_SYSTEM_REQUIRED = [uint32]1            # 0x00000001

# ============================================================
#  配置
# ============================================================
function Get-UgDefaultConfig {
    $cfg = @{}
    foreach ($k in $Script:UgDefaults.Keys) { $cfg[$k] = $Script:UgDefaults[$k] }
    return $cfg
}

function Get-UgConfig {
    param([string]$Path = (Join-Path $Script:UgRoot 'config.json'))

    $cfg = Get-UgDefaultConfig
    $bootLog = Join-Path $Script:UgRoot 'logs\upsguard.log'
    $loaded = $false
    foreach ($cand in @($Path, ($Path + '.bak'))) {
        if (-not (Test-Path -LiteralPath $cand)) { continue }
        try {
            $user = Get-Content -LiteralPath $cand -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($user) {
                foreach ($p in $user.PSObject.Properties) { $cfg[$p.Name] = $p.Value }
                $loaded = $true
                if ($cand -ne $Path) {
                    Write-UgLog -Message "主配置损坏，已从备份恢复：$cand" -Level WARN -Path $bootLog
                }
                break
            }
        } catch {
            Write-UgLog -Message "配置文件解析失败（$cand）：$($_.Exception.Message)" -Level ERROR -Path $bootLog
        }
    }
    if (-not $loaded) {
        if (Test-Path -LiteralPath $Path) {
            # 配置存在但主文件与备份都损坏：保守回退 = 默认值 + 强制演练，绝不按默认参数真关机
            $cfg.DryRun = $true
            Write-UgLog -Message '配置损坏且无可用备份：已回退默认值并强制演练模式（不会真正关机），请检查 config.json' -Level ERROR -Path $bootLog
        } else {
            try { Save-UgConfig -Config $cfg -Path $Path } catch { }  # 并发首建竞争：别人已建好则直接读
            if (Test-Path -LiteralPath $Path) { return Get-UgConfig -Path $Path }
            Write-UgLog -Message "未找到配置文件，已生成默认配置：$Path" -Level WARN -Path $bootLog
        }
    }

    # 数值字段：类型纠正 + 范围钳制（防手改越界导致 GUI 控件抛异常 / 守护行为异常）
    $ranges = @{
        PollIntervalSeconds        = @(1, 60)
        DelayBeforeShutdownSeconds = @(10, 3600)
        ShutdownCountdownSeconds   = @(0, 300)
        BatteryThresholdPercent    = @(1, 80)
        LogMaxSizeKB               = @(64, 102400)
    }
    foreach ($k in $ranges.Keys) {
        $v = 0
        if (-not [int]::TryParse([string]$cfg[$k], [ref]$v)) {
            Write-UgLog -Message "配置字段 $k 不是整数，已回退默认值 $($Script:UgDefaults[$k])" -Level WARN -Path $bootLog
            $v = [int]$Script:UgDefaults[$k]
        }
        $lo = $ranges[$k][0]; $hi = $ranges[$k][1]
        if ($v -lt $lo -or $v -gt $hi) {
            $clamped = [Math]::Max($lo, [Math]::Min($hi, $v))
            Write-UgLog -Message "配置字段 $k=$v 越界（允许 $lo-$hi），已钳制为 $clamped" -Level WARN -Path $bootLog
            $v = $clamped
        }
        $cfg[$k] = $v
    }
    foreach ($k in @('ForceCloseApps','Notify','KeepAwakeWhileOnBattery','AutoStart','SilentStart','ManageSleepSettings','DisableHibernate','DryRun')) {
        if ($cfg[$k] -is [string]) { $cfg[$k] = ([string]$cfg[$k] -eq 'true') }
        else { $cfg[$k] = [bool]$cfg[$k] }
    }

    if ($cfg.Action -notin @('Shutdown', 'Hibernate')) {
        Write-UgLog -Message 'Action 只能是 Shutdown 或 Hibernate，已回退为 Shutdown' -Level WARN -Path $bootLog
        $cfg.Action = 'Shutdown'
    }
    return $cfg
}

function Save-UgConfig {
    param([hashtable]$Config, [string]$Path = (Join-Path $Script:UgRoot 'config.json'))
    $ordered = [ordered]@{}
    foreach ($k in $Script:UgDefaults.Keys) { $ordered[$k] = $Config[$k] }
    foreach ($k in $Config.Keys) { if (-not $ordered.Contains($k)) { $ordered[$k] = $Config[$k] } }
    $json = $ordered | ConvertTo-Json -Depth 5
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    # 原子写：先写临时文件再替换，避免守护热加载读到半截 JSON（唯一临时名防并发踩踏）
    $tmp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $Path) {
        $oldOk = $false
        try { $null = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json; $oldOk = $true } catch { }
        if ($oldOk) {
            # NTFS 原子替换，并把上一份好配置留作 .bak（损坏的旧文件不配进备份）
            try { [System.IO.File]::Replace($tmp, $Path, ($Path + '.bak')); return } catch { }
        }
        Remove-Item -LiteralPath $Path -Force
    }
    [System.IO.File]::Move($tmp, $Path)
}

function Resolve-UgPath {
    param([string]$Path, [string]$Base = $Script:UgRoot)
    if (-not $Path) { return $null }
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path $Base $Path)
}

# ============================================================
#  日志
# ============================================================
function Write-UgLog {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'OK', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [string]$Path,
        [switch]$Echo,
        [int]$MaxKB = 2048
    )
    $line = '[{0}] [{1}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message

    if ($Echo) {
        switch ($Level) {
            'WARN'  { Write-Host $line -ForegroundColor Yellow }
            'ERROR' { Write-Host $line -ForegroundColor Red }
            'OK'    { Write-Host $line -ForegroundColor Green }
            default { Write-Host $line }
        }
    }

    if (-not $Path) { return }
    try {
        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if ((Test-Path -LiteralPath $Path) -and ((Get-Item -LiteralPath $Path).Length -gt ($MaxKB * 1024))) {
            Move-Item -LiteralPath $Path -Destination ($Path + '.1') -Force
        }
        [System.IO.File]::AppendAllText($Path, $line + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

# ============================================================
#  电源状态
# ============================================================
function Get-UgPower {
    $p = [UpsGuard.Power]::GetStatus()
    if ($null -eq $p) { throw 'GetSystemPowerStatus 调用失败' }

    $ac = '未知'
    switch ($p.ACLineStatus) {
        0 { $ac = '电池供电' }
        1 { $ac = '市电供电' }
    }

    [pscustomobject]@{
        OnBattery     = ($p.ACLineStatus -eq 0)
        AcDescription = $ac
        Percent       = $p.BatteryPercent
        Charging      = $p.IsCharging
        HasBattery    = $p.HasBattery
        IsLow         = $p.IsLow
        IsCritical    = $p.IsCritical
        LifeSeconds   = $p.BatteryLifeSeconds
    }
}

function Format-UgLife {
    param([int]$Seconds)
    if ($Seconds -lt 0) { return '未知' }
    # 必须用 Floor：PowerShell 的 [int] 是银行家舍入，3599 秒会显示成 "1 小时 60 分"
    return ('{0} 小时 {1} 分' -f [int][Math]::Floor($Seconds / 3600), [int][Math]::Floor(($Seconds % 3600) / 60))
}

function Format-UgPercent {
    param([int]$Percent)
    if ($Percent -lt 0) { return '未知' }
    return "$Percent%"
}

# ============================================================
#  通知
# ============================================================
function Show-UgNotice {
    param([string]$Title, [string]$Message)
    # 1) Windows 通知中心
    try {
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $t = [System.Security.SecurityElement]::Escape($Title)
        $m = [System.Security.SecurityElement]::Escape($Message)
        $xml = '<toast><visual><binding template="ToastGeneric"><text>' + $t + '</text><text>' + $m + '</text></binding></visual></toast>'
        $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
        $doc.LoadXml($xml)
        $toast = New-Object Windows.UI.Notifications.ToastNotification $doc
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
        return
    } catch { }
    # 2) 老式消息框
    try {
        if (Get-Command msg.exe -ErrorAction SilentlyContinue) {
            & msg.exe * /time:120 ($Title + "`r`n" + $Message) 2>&1 | Out-Null
        }
    } catch { }
}

# ============================================================
#  执行动作
# ============================================================
function Invoke-UgAction {
    param([hashtable]$Config, [hashtable]$Runtime, [string]$Reason)

    $action = $Config.Action
    $dryRun = [bool]$Config.DryRun -or [bool]$Runtime.DryRun
    $secs   = [int]$Config.ShutdownCountdownSeconds
    $force  = if ($Config.ForceCloseApps) { '/f' } else { '' }
    $label  = if ($action -eq 'Hibernate') { '休眠' } else { '关机' }

    if ($dryRun) {
        Write-UgLog -Message "[DryRun] 本应执行$label（原因：$Reason），已跳过" -Level WARN -Path $Runtime.LogPath -Echo:$Runtime.Echo -MaxKB $Runtime.LogMaxKB
        $Runtime.ShutdownIssued   = $true
        $Runtime.ShutdownIssuedAt = Get-Date
        return
    }

    try {
        Write-UgLog -Message "执行$label（原因：$Reason）" -Level WARN -Path $Runtime.LogPath -Echo:$Runtime.Echo -MaxKB $Runtime.LogMaxKB
        if ($action -eq 'Hibernate') {
            & shutdown.exe /h | Out-Null
            if ($LASTEXITCODE -eq 0) { $Runtime.HibernateIssued = $true }
            if ($LASTEXITCODE -ne 0) {
                Write-UgLog -Message "休眠失败（退出码 $LASTEXITCODE，可能未启用休眠），回退为关机" -Level ERROR -Path $Runtime.LogPath -Echo:$Runtime.Echo
                if ($secs -gt 0) { & shutdown.exe /s $force /t $secs | Out-Null } else { & shutdown.exe /s $force /t 0 | Out-Null }
            }
        } else {
            if ($secs -gt 0) { & shutdown.exe /s $force /t $secs | Out-Null } else { & shutdown.exe /s $force /t 0 | Out-Null }
            if ($LASTEXITCODE -ne 0) {
                Write-UgLog -Message "关机命令返回退出码 $LASTEXITCODE" -Level ERROR -Path $Runtime.LogPath -Echo:$Runtime.Echo
            }
        }
        $Runtime.ShutdownIssued   = $true
        $Runtime.ShutdownIssuedAt = Get-Date
    } catch {
        Write-UgLog -Message "执行$label 出错：$($_.Exception.Message)" -Level ERROR -Path $Runtime.LogPath -Echo:$Runtime.Echo
    }
}

# ============================================================
#  运行时
# ============================================================
function New-UgRuntime {
    param([hashtable]$Config, [string]$LogPath)

    @{
        OnBatterySince     = $null
        ShutdownIssued     = $false
        ShutdownIssuedAt   = $null
        HibernateIssued    = $false
        Suppressed         = $false
        ExecutionStateHeld = $false
        LastHeartbeat      = Get-Date
        LastSnapshot       = $null
        CancelRequested    = $false
        CountdownRemaining = $null
        LogPath            = $LogPath
        LogMaxKB           = 2048
        Echo               = $false
        Simulate           = $false
        DryRun             = $false
        GuardActive        = $true
        ExternalGuard      = $false
        Mutex              = $null
        HeartbeatPath      = $null
        LastHbWrite        = $null
        StartedAt          = Get-Date
    }
}

function Initialize-UgRuntime {
    param([hashtable]$Config, [hashtable]$Runtime, [switch]$Echo, [switch]$SkipMutex)

    $Runtime.Echo    = [bool]$Echo
    $Runtime.LogPath = Resolve-UgPath -Path $Config.LogFile
    $Runtime.LogMaxKB = [int]$Config.LogMaxSizeKB
    $Runtime.HeartbeatPath = Join-Path $Script:UgRoot 'logs\guard.heartbeat'
    $hbDir = Split-Path -Parent $Runtime.HeartbeatPath
    if (-not (Test-Path $hbDir)) { New-Item -ItemType Directory -Path $hbDir -Force | Out-Null }

    if (-not $SkipMutex) {
        # 单实例锁。本机普通用户在没有任何实例时可正常创建 Global 对象，
        # 因此“被拒绝访问”基本等价于：另有一个不同权限的实例（通常是 SYSTEM 计划任务）在跑。
        # 这种情况绝不能让进程崩，也不能再起第二个守护 —— 只做显示与配置。
        $mutex = $null
        $err = $null
        try {
            $mutex = New-Object System.Threading.Mutex($false, $Script:UgMutexName)
        } catch {
            $err = $_.Exception.Message
        }

        if ($mutex) {
            $ok = $false
            try { $ok = $mutex.WaitOne(0, $false) }
            catch [System.Threading.AbandonedMutexException] { $ok = $true }  # 上一任崩溃遗弃了锁：WaitOne 实际已拿到锁，应接管守护
            catch { $ok = $false }
            if ($ok) {
                $Runtime.Mutex       = $mutex
                $Runtime.GuardActive = $true
            } else {
                $Runtime.GuardActive   = $false
                $Runtime.ExternalGuard = $true
                try { $mutex.Dispose() } catch { }
            }
        } else {
            $Runtime.GuardActive   = $false
            $Runtime.ExternalGuard = $true
        }
    }

    if ($Runtime.GuardActive) {
        Write-UgLog -Message "==== UpsGuard v$($Script:UgVersion) 启动 ====" -Level OK -Path $Runtime.LogPath -Echo:$Runtime.Echo -MaxKB $Runtime.LogMaxKB
        $msg = '宽限期 {0}s | 关机倒计时 {1}s | 电量阈值 {2}% | 动作 {3} | 轮询 {4}s | 演练={5}' -f `
            $Config.DelayBeforeShutdownSeconds, $Config.ShutdownCountdownSeconds, $Config.BatteryThresholdPercent,
            $Config.Action, $Config.PollIntervalSeconds, ([bool]$Config.DryRun -or [bool]$Runtime.DryRun)
        Write-UgLog -Message $msg -Path $Runtime.LogPath -Echo:$Runtime.Echo -MaxKB $Runtime.LogMaxKB
    } else {
        Write-UgLog -Message '检测到另一个 UpsGuard 守护正在运行（很可能是 SYSTEM 计划任务）—— 本实例只做界面/配置，不重复守护' -Level WARN -Path $Runtime.LogPath -Echo:$Runtime.Echo
    }
}

function Close-UgRuntime {
    param([hashtable]$Runtime)
    if ($Runtime.ExecutionStateHeld) {
        try { [void][UpsGuard.Power]::SetThreadExecutionState($Script:ES_CONTINUOUS) } catch { }
    }
    if ($Runtime.Mutex) {
        try { $Runtime.Mutex.ReleaseMutex() } catch { }
        try { $Runtime.Mutex.Dispose() } catch { }
        $Runtime.Mutex = $null
    }
}

# ============================================================
#  状态机（单步执行，返回事件列表）
# ============================================================
function Step-UgGuard {
    param([hashtable]$Runtime, [hashtable]$Config)

    $events = New-Object System.Collections.ArrayList
    $log    = { param($m, $l) Write-UgLog -Message $m -Level $l -Path $Runtime.LogPath -Echo:$Runtime.Echo -MaxKB $Runtime.LogMaxKB }

    try { $snap = Get-UgPower }
    catch {
        & $log "轮询异常：$($_.Exception.Message)" 'ERROR'
        return $events
    }

    if ($Runtime.Simulate) {
        $snap.OnBattery     = $true
        $snap.AcDescription = '电池供电（模拟）'
        if ($snap.Percent -lt 0) { $snap.Percent = 80 }
    }
    $Runtime.LastSnapshot = $snap

    # 心跳文件：跨会话、跨权限都能读，用来判断“守护到底在不在跑”
    if ($Runtime.HeartbeatPath) {
        if (-not $Runtime.LastHbWrite -or ((Get-Date) - $Runtime.LastHbWrite).TotalSeconds -ge 25) {
            try {
                [System.IO.File]::WriteAllText($Runtime.HeartbeatPath, (Get-Date).ToString('s'), (New-Object System.Text.UTF8Encoding($false)))
                $Runtime.LastHbWrite = Get-Date
            } catch { }
        }
    }

    $now    = Get-Date
    $delay  = [int]$Config.DelayBeforeShutdownSeconds
    $thresh = [int]$Config.BatteryThresholdPercent

    # ---------- 手动取消 ----------
    if ($Runtime.CancelRequested) {
        $Runtime.CancelRequested = $false
        if (-not $Runtime.Suppressed) {
            $Runtime.Suppressed = $true
            if ($Runtime.ShutdownIssued -and -not $Runtime.HibernateIssued -and -not ([bool]$Config.DryRun -or [bool]$Runtime.DryRun)) {
                & shutdown.exe /a | Out-Null
            }
            $Runtime.ShutdownIssued   = $false
            $Runtime.ShutdownIssuedAt = $null
            $Runtime.HibernateIssued  = $false
            & $log '收到手动取消请求：本次断电不再自动关机（市电恢复后重新武装）' 'WARN'
            [void]$events.Add(@{ Type = 'Cancelled' })
        }
    }

    # ---------- 市电正常 ----------
    if (-not $snap.OnBattery) {
        if ($null -ne $Runtime.OnBatterySince) {
            $dur = [int][Math]::Floor(($now - $Runtime.OnBatterySince).TotalSeconds)
            & $log "市电已恢复（本次断电持续 $dur 秒），取消关机计划" 'OK'
            [void]$events.Add(@{ Type = 'AcRestored'; Duration = $dur })

            if ($Runtime.ShutdownIssued -and -not $Runtime.HibernateIssued -and -not ([bool]$Config.DryRun -or [bool]$Runtime.DryRun)) {
                & shutdown.exe /a | Out-Null
                if ($LASTEXITCODE -eq 0) { & $log '已撤销系统关机命令（shutdown /a 成功）' 'OK' }
                else { & $log "shutdown /a 返回 $LASTEXITCODE（可能已无待执行关机）" 'WARN' }
            }
            $Runtime.OnBatterySince   = $null
            $Runtime.ShutdownIssued   = $false
            $Runtime.ShutdownIssuedAt = $null
            $Runtime.HibernateIssued  = $false
        }
        $Runtime.Suppressed         = $false
        $Runtime.CountdownRemaining = $null

        if ($Runtime.ExecutionStateHeld) {
            [void][UpsGuard.Power]::SetThreadExecutionState($Script:ES_CONTINUOUS)
            $Runtime.ExecutionStateHeld = $false
            & $log '已解除“阻止自动睡眠”' 'INFO'
        }

        if (($now - $Runtime.LastHeartbeat).TotalMinutes -ge 30) {
            & $log ('心跳：市电正常，电量 {0}，监控中' -f (Format-UgPercent $snap.Percent)) 'INFO'
            $Runtime.LastHeartbeat = $now
        }
        return $events
    }

    # ---------- 电池供电 ----------
    if ($null -eq $Runtime.OnBatterySince) {
        $Runtime.OnBatterySince = $now
        & $log ('检测到市电中断，已切换到电池供电（电量 {0}）' -f (Format-UgPercent $snap.Percent)) 'WARN'
        [void]$events.Add(@{ Type = 'AcLost'; Percent = $snap.Percent; Delay = $delay })

        if ($Config.KeepAwakeWhileOnBattery -and -not $Runtime.ExecutionStateHeld) {
            [void][UpsGuard.Power]::SetThreadExecutionState($Script:ES_CONTINUOUS -bor $Script:ES_SYSTEM_REQUIRED)
            $Runtime.ExecutionStateHeld = $true
            & $log '已请求系统保持唤醒，避免断电后自动睡眠导致无法关机' 'INFO'
        }
    }

    $elapsed = [int][Math]::Floor(($now - $Runtime.OnBatterySince).TotalSeconds)

    if ($Runtime.Suppressed) {
        $Runtime.CountdownRemaining = $null
        if (($now - $Runtime.LastHeartbeat).TotalMinutes -ge 10) {
            & $log ('心跳：电池供电（已手动取消自动关机），电量 {0}，已 {1} 秒' -f (Format-UgPercent $snap.Percent), $elapsed) 'WARN'
            $Runtime.LastHeartbeat = $now
        }
        return $events
    }

    if ($Runtime.ShutdownIssued) {
        $Runtime.CountdownRemaining = 0
        if (($now - $Runtime.LastHeartbeat).TotalSeconds -ge 30) {
            & $log ('心跳：关机命令已发出，等待系统关闭（电量 {0}）' -f (Format-UgPercent $snap.Percent)) 'WARN'
            $Runtime.LastHeartbeat = $now
        }
        return $events
    }

    if (($snap.Percent -ge 0) -and ($snap.Percent -le $thresh)) {
        $Runtime.CountdownRemaining = 0
        [void]$events.Add(@{ Type = 'Shutdown'; Reason = "电池电量低于 ${thresh}%"; Percent = $snap.Percent })
        Invoke-UgAction -Config $Config -Runtime $Runtime -Reason "电池电量低于 ${thresh}%"
        return $events
    }

    if ($elapsed -ge $delay) {
        $Runtime.CountdownRemaining = 0
        [void]$events.Add(@{ Type = 'Shutdown'; Reason = "断电超过 ${delay} 秒"; Percent = $snap.Percent })
        Invoke-UgAction -Config $Config -Runtime $Runtime -Reason "断电超过 ${delay} 秒"
        return $events
    }

    $remain = $delay - $elapsed
    $Runtime.CountdownRemaining = $remain
    [void]$events.Add(@{ Type = 'Counting'; Remaining = $remain })
    if (($now - $Runtime.LastHeartbeat).TotalSeconds -ge 30) {
        & $log ('宽限期倒计时：剩余 {0}s（电量 {1}），市电恢复即取消' -f $remain, (Format-UgPercent $snap.Percent)) 'INFO'
        $Runtime.LastHeartbeat = $now
    }
    return $events
}

# ============================================================
#  系统电源策略（睡眠 / 休眠）—— 改这些需要管理员权限
# ============================================================
function Test-UgAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-UgPowerIndex {
    param([string]$Sub, [string]$Setting)
    try {
        $raw = & powercfg.exe /query SCHEME_CURRENT $Sub $Setting 2>$null
        if (-not $raw) { return $null }
        # powercfg 的本地化文案不可靠，直接取输出里最后两个 8 位十六进制值（先 AC 后 DC）
        $m = [regex]::Matches(($raw -join "`n"), '0x([0-9A-Fa-f]{8})')
        if ($m.Count -lt 2) { return $null }
        return @{
            AC = [int64][Convert]::ToUInt32($m[$m.Count - 2].Groups[1].Value, 16)
            DC = [int64][Convert]::ToUInt32($m[$m.Count - 1].Groups[1].Value, 16)
        }
    } catch { return $null }
}

function Set-UgPowerIndex {
    param([string]$Sub, [string]$Setting, $AC = $null, $DC = $null)
    $ok = $true
    if ($null -ne $AC -and [int]$AC -ge 0) {
        & powercfg.exe /setacvalueindex SCHEME_CURRENT $Sub $Setting ([int]$AC) | Out-Null
        if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    if ($null -ne $DC -and [int]$DC -ge 0) {
        & powercfg.exe /setdcvalueindex SCHEME_CURRENT $Sub $Setting ([int]$DC) | Out-Null
        if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    & powercfg.exe /setactive SCHEME_CURRENT | Out-Null
    return $ok
}

function Get-UgHibernateEnabled {
    # 注意：HibernateEnabled 这个值在部分机器上根本不存在（只有 HibernateEnabledDefault），
    # 老写法会误判成“已关闭”，所以这里做了三级回退。
    try {
        $v = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabled -ErrorAction Stop).HibernateEnabled
        return ($v -eq 1)
    } catch {
        try {
            $d = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabledDefault -ErrorAction Stop).HibernateEnabledDefault
            return ($d -eq 1)
        } catch { return $true }
    }
}

function Get-UgPowerPolicyState {
    $s = Get-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'STANDBYIDLE'
    [pscustomobject]@{
        StandbyAC      = if ($s) { [int]$s.AC } else { -1 }
        StandbyDC      = if ($s) { [int]$s.DC } else { -1 }
        HibernateOn    = Get-UgHibernateEnabled
    }
}

function Apply-UgPowerPolicy {
    param([hashtable]$Config, [string]$ConfigPath, [string]$LogPath)

    $log = { param($m, $l) Write-UgLog -Message $m -Level $l -Path $LogPath }
    $ok = $true

    if (-not (Test-UgAdmin)) {
        & $log '修改电源策略需要管理员权限，已取消（请点界面上的「应用电源策略」，或以管理员运行 Apply-PowerPolicy.cmd）' 'ERROR'
        return $false
    }

    # ---- 电池供电时不睡眠 / 不休眠 ----
    if ($Config.ManageSleepSettings) {
        $s = Get-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'STANDBYIDLE'
        $h = Get-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'HIBERNATEIDLE'

        if ($s -and [int]$Config.PowerBackupStandbyDC -lt 0) {
            $Config.PowerBackupStandbyAC = $s.AC
            $Config.PowerBackupStandbyDC = $s.DC
            & $log ('已备份原待机超时：交流={0}s 直流={1}s' -f $s.AC, $s.DC) 'INFO'
        }
        if ($h -and [int]$Config.PowerBackupHibIdleDC -lt 0) {
            $Config.PowerBackupHibIdleAC = $h.AC
            $Config.PowerBackupHibIdleDC = $h.DC
        }

        if (Set-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'STANDBYIDLE' -DC 0) {
            & $log '已设置：电池供电时不进入待机（STANDBYIDLE 直流=0）' 'OK'
        } else { $ok = $false; & $log '设置 STANDBYIDLE 失败' 'ERROR' }

        if (Set-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'HIBERNATEIDLE' -DC 0) {
            & $log '已设置：电池供电时不自动休眠（HIBERNATEIDLE 直流=0）' 'OK'
        } else { & $log '设置 HIBERNATEIDLE 失败' 'ERROR' }
    }
    elseif ([int]$Config.PowerBackupStandbyDC -ge 0) {
        Set-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'STANDBYIDLE' -DC $Config.PowerBackupStandbyDC | Out-Null
        if ([int]$Config.PowerBackupHibIdleDC -ge 0) {
            Set-UgPowerIndex -Sub 'SUB_SLEEP' -Setting 'HIBERNATEIDLE' -DC $Config.PowerBackupHibIdleDC | Out-Null
        }
        & $log ('已恢复原待机超时：直流={0} 秒' -f $Config.PowerBackupStandbyDC) 'OK'
        $Config.PowerBackupStandbyAC = -1
        $Config.PowerBackupStandbyDC = -1
        $Config.PowerBackupHibIdleAC = -1
        $Config.PowerBackupHibIdleDC = -1
    }

    # ---- 休眠功能开关 ----
    $hibOn = Get-UgHibernateEnabled
    if ($Config.DisableHibernate) {
        if ([int]$Config.PowerBackupHibEnabled -lt 0) {
            $Config.PowerBackupHibEnabled = if ($hibOn) { 1 } else { 0 }
        }
        if ($hibOn) {
            & powercfg.exe /h off | Out-Null
            if ($LASTEXITCODE -eq 0) { & $log '已关闭系统休眠（powercfg /h off），hiberfil.sys 随之删除' 'OK' }
            else { $ok = $false; & $log "关闭休眠失败，退出码 $LASTEXITCODE" 'ERROR' }
        } else {
            & $log '系统休眠本来就是关闭状态' 'INFO'
        }
    }
    elseif ([int]$Config.PowerBackupHibEnabled -eq 1) {
        & powercfg.exe /h on | Out-Null
        if ($LASTEXITCODE -eq 0) { & $log '已重新开启系统休眠（powercfg /h on）' 'OK' }
        $Config.PowerBackupHibEnabled = -1
    }

    try { Save-UgConfig -Config $Config -Path $ConfigPath } catch { }
    return $ok
}

# ============================================================
#  事件 -> 桌面通知（Cli 用；Gui 自己弹气泡）
# ============================================================
# ============================================================
#  守护状态自检（跨会话可读，不依赖计划任务可见性）
# ============================================================
function Get-UgGuardStatus {
    $hbPath = Join-Path $Script:UgRoot 'logs\guard.heartbeat'
    $logPath = Join-Path $Script:UgRoot 'logs\upsguard.log'

    $hbAge = $null
    if (Test-Path -LiteralPath $hbPath) {
        try { $hbAge = ((Get-Date) - (Get-Item -LiteralPath $hbPath).LastWriteTime).TotalSeconds } catch { }
    }

    $logAge = $null
    if (Test-Path -LiteralPath $logPath) {
        try { $logAge = ((Get-Date) - (Get-Item -LiteralPath $logPath).LastWriteTime).TotalSeconds } catch { }
    }

    # 会话 0 的 powershell 通常是 SYSTEM 计划任务在跑（不需要管理员也能看到进程）
    $sysProcs = @(Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq 0 })
    $ownProcs = @(Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 })

    $alive = $false
    $how = ''
    if ($null -ne $hbAge -and $hbAge -le 90) { $alive = $true; $how = "心跳 {0} 秒前" -f [int]$hbAge }
    elseif ($sysProcs.Count -gt 0 -and $null -ne $logAge -and $logAge -le 2100) { $alive = $true; $how = "会话0 进程在跑，最近日志 {0} 分钟前" -f [int]($logAge / 60) }
    elseif ($null -eq $hbAge -and $null -ne $logAge -and $logAge -le 400) { $alive = $true; $how = "最近日志 {0} 秒前（无心跳文件，旧版守护兜底）" -f [int]$logAge }

    # 计划任务：以 SYSTEM 注册时标准用户读不到，属正常，仅作参考
    $taskState = '不可见（若以 SYSTEM 注册属正常）'
    try {
        $t = Get-ScheduledTask -TaskName 'UpsGuard' -ErrorAction Stop
        $taskState = [string]$t.State
    } catch { }

    [pscustomobject]@{
        Alive         = $alive
        How           = $how
        HeartbeatAge  = $hbAge
        LogAge        = $logAge
        TaskState     = $taskState
        Session0Procs = $sysProcs.Count
        HeartbeatPath = $hbPath
    }
}

function Send-UgEventNotice {
    param([hashtable]$Config, [hashtable]$Runtime, $Events)

    if (-not $Config.Notify) { return }
    $label = if ($Config.Action -eq 'Hibernate') { '休眠' } else { '关机' }
    $dry = ([bool]$Config.DryRun -or [bool]$Runtime.DryRun)

    foreach ($e in $Events) {
        switch ($e.Type) {
            'AcLost' {
                $suffix = '若 {0} 秒内未恢复，将自动{1}。' -f $e.Delay, $label
                if ($dry) { $suffix = '[演练模式] ' + $suffix }
                Show-UgNotice -Title 'UpsGuard：市电中断' -Message "已切换到电池供电。$suffix"
            }
            'AcRestored' {
                Show-UgNotice -Title 'UpsGuard' -Message "市电已恢复，已取消自动$label。"
            }
            'Shutdown' {
                $t = if ($dry) { 'UpsGuard 演练' } else { "UpsGuard：即将$label" }
                $m = if ($dry) { "已触发自动$label（原因：$($e.Reason)），演练模式不会真正执行。" }
                     else { "原因：$($e.Reason)。现在恢复市电会自动取消。" }
                Show-UgNotice -Title $t -Message $m
            }
            'Cancelled' {
                Show-UgNotice -Title 'UpsGuard' -Message "已取消本次自动$label，市电恢复后会重新武装。"
            }
        }
    }
}
