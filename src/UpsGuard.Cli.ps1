#Requires -Version 5.1
<#
.SYNOPSIS
    UpsGuard 命令行版（守护进程 / 计划任务入口）。

.DESCRIPTION
    无界面常驻运行：轮询电源状态，市电断开超过宽限期就自动关机。
    逻辑全部在 UpsGuard.Core.ps1，本文件只负责“循环 + 参数 + 自检”。

.PARAMETER ConfigPath
    配置文件路径，默认项目根目录 config.json。

.PARAMETER Once
    只读一次电源状态并打印后退出（自检用，绝不关机）。

.PARAMETER SimulateBattery
    模拟“市电已断开”，用于演练倒计时逻辑（建议配合 -ForceDryRun）。

.PARAMETER CancelPending
    通知正在运行的实例放弃本次自动关机（写 cancel.flag）。

.PARAMETER ForceDryRun
    强制演练模式：只写日志 / 弹通知，绝不真正关机。

.EXAMPLE
    .\UpsGuard.Cli.ps1 -Once
.EXAMPLE
    .\UpsGuard.Cli.ps1 -SimulateBattery -ForceDryRun -ConfigPath ..\config.demo.json
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$Once,
    [switch]$SimulateBattery,
    [switch]$CancelPending,
    [switch]$ForceDryRun,
    [switch]$PowerApply,
    [switch]$PowerRestore,
    [switch]$Status
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'UpsGuard.Core.ps1')

if (-not $ConfigPath) { $ConfigPath = Join-Path $Script:UgRoot 'config.json' }
$config = Get-UgConfig -Path $ConfigPath

# ---------------- 电源策略（需要管理员）----------------
if ($PowerApply -or $PowerRestore) {
    $logPath = Resolve-UgPath -Path $config.LogFile
    if ($PowerRestore) {
        $config.ManageSleepSettings = $false
        $config.DisableHibernate    = $false
    }
    $ok = Apply-UgPowerPolicy -Config $config -ConfigPath $ConfigPath -LogPath $logPath
    if ($ok) {
        Write-Host '电源策略已应用。' -ForegroundColor Green
        exit 0
    }
    Write-Host '电源策略应用失败（多半是没有管理员权限）。' -ForegroundColor Red
    exit 1
}

# ---------------- 守护状态 ----------------
if ($Status) {
    $st = Get-UgGuardStatus
    Write-Host ''
    Write-Host ("  UpsGuard v{0} 守护状态" -f $Script:UgVersion) -ForegroundColor Cyan
    Write-Host '  ----------------------------------------'
    if ($st.Alive) {
        Write-Host ("  守护     : 运行中（{0}）" -f $st.How) -ForegroundColor Green
    } else {
        Write-Host '  守护     : 未在运行（没有心跳、最近也没有日志写入）' -ForegroundColor Red
    }
    Write-Host ("  计划任务 : {0}" -f $st.TaskState)
    Write-Host ("  会话0进程: {0} 个（SYSTEM 计划任务通常在这里）" -f $st.Session0Procs)
    $hbTxt = if ($null -eq $st.HeartbeatAge) { '还没有心跳文件（旧版守护不会写）' } else { '{0} 秒前' -f [int]$st.HeartbeatAge }
    Write-Host ("  心跳     : {0}" -f $hbTxt)
    Write-Host ("  日志     : {0}" -f $(if ($null -eq $st.LogAge) { '尚未产生' } else { '{0} 秒前写入' -f [int]$st.LogAge }))
    Write-Host '  ----------------------------------------'
    if (Test-Path -LiteralPath $st.HeartbeatPath) { }
    $lp = Resolve-UgPath -Path $config.LogFile
    if (Test-Path -LiteralPath $lp) {
        Write-Host '  最近日志：' -ForegroundColor Cyan
        Get-Content -LiteralPath $lp -Tail 3 -Encoding UTF8 | ForEach-Object { '    ' + $_ }
    }
    Write-Host ''
    if ($st.Alive) { exit 0 } else { exit 1 }
}

# ---------------- 自检 ----------------
if ($Once) {
    $snap = Get-UgPower
    if ($SimulateBattery) {
        $snap.OnBattery = $true
        $snap.AcDescription = '电池供电（模拟）'
        if ($snap.Percent -lt 0) { $snap.Percent = 80 }
    }
    Write-Host ''
    Write-Host ("  UpsGuard v{0} 电源状态自检" -f $Script:UgVersion) -ForegroundColor Cyan
    Write-Host '  --------------------------------------'
    Write-Host ("  电源状态 : {0}" -f $snap.AcDescription)
    Write-Host ("  电池电量 : {0}" -f (Format-UgPercent $snap.Percent))
    Write-Host ("  正在充电 : {0}" -f $snap.Charging)
    Write-Host ("  剩余续航 : {0}" -f (Format-UgLife $snap.LifeSeconds))
    Write-Host ("  有电池   : {0}" -f $snap.HasBattery)
    Write-Host ("  电量低   : {0}   临界: {1}" -f $snap.IsLow, $snap.IsCritical)
    $pol = Get-UgPowerPolicyState
    $standbyTxt = if ($pol.StandbyDC -lt 0) { '未知' } elseif ($pol.StandbyDC -eq 0) { '从不（已禁止睡眠）' } else { "$($pol.StandbyDC) 秒" }
    Write-Host ("  电池待机 : {0}" -f $standbyTxt)
    Write-Host ("  系统休眠 : {0}" -f $(if ($pol.HibernateOn) { '已启用' } else { '已关闭' }))
    Write-Host ("  管理员   : {0}" -f (Test-UgAdmin))
    Write-Host '  --------------------------------------'
    Write-Host ("  宽限期   : {0} 秒" -f $config.DelayBeforeShutdownSeconds)
    Write-Host ("  关机阈值 : 电量 <= {0}%" -f $config.BatteryThresholdPercent)
    Write-Host ("  关机动作 : {0}（演练：{1}）" -f $config.Action, ([bool]$config.DryRun -or [bool]$ForceDryRun))
    Write-Host ''
    exit 0
}

# ---------------- 手动取消 ----------------
if ($CancelPending) {
    $flag = Join-Path $Script:UgRoot 'cancel.flag'
    try {
        Set-Content -LiteralPath $flag -Value ((Get-Date).ToString('s')) -Encoding ASCII
        Write-Host '已提交取消请求：本次断电不会自动关机（市电恢复后自动重新武装）。' -ForegroundColor Yellow
    } catch {
        Write-Host "写入取消标志失败：$($_.Exception.Message)" -ForegroundColor Red
    }
    exit 0
}

# ---------------- 守护循环 ----------------
$runtime = New-UgRuntime -Config $config -LogPath (Resolve-UgPath -Path $config.LogFile)
$runtime.Simulate = [bool]$SimulateBattery
$runtime.DryRun   = [bool]$ForceDryRun
Initialize-UgRuntime -Config $config -Runtime $runtime -Echo

if (-not $runtime.GuardActive) {
    Write-Host '已有一个 UpsGuard 实例在运行，本次退出。' -ForegroundColor Yellow
    exit 0
}

$poll = [int]$config.PollIntervalSeconds
if ($poll -lt 1)   { $poll = 1 }
if ($poll -gt 300) { $poll = 300 }

$flagFile = Join-Path $Script:UgRoot 'cancel.flag'
$reloadFlag = Join-Path $Script:UgRoot 'config.dirty'

try {
    while ($true) {
        # 配置热加载：托盘程序保存后会写 config.dirty，这里重读一次，无需重启任务
        if (Test-Path -LiteralPath $reloadFlag) {
            Remove-Item -LiteralPath $reloadFlag -Force -ErrorAction SilentlyContinue
            $newConfig = Get-UgConfig -Path $ConfigPath
            $config = $newConfig
            $runtime.LogPath = Resolve-UgPath -Path $config.LogFile
            $runtime.LogMaxKB = [int]$config.LogMaxSizeKB
            $poll = [int]$config.PollIntervalSeconds
            if ($poll -lt 1) { $poll = 1 }
            if ($poll -gt 300) { $poll = 300 }
            Write-UgLog -Message ('配置已热加载：宽限期 {0}s / 倒计时 {1}s / 阈值 {2}% / 动作 {3}' -f `
                $config.DelayBeforeShutdownSeconds, $config.ShutdownCountdownSeconds, `
                $config.BatteryThresholdPercent, $config.Action) -Level OK -Path $runtime.LogPath -Echo
        }

        if (Test-Path -LiteralPath $flagFile) {
            Remove-Item -LiteralPath $flagFile -Force -ErrorAction SilentlyContinue
            $runtime.CancelRequested = $true
        }
        $events = Step-UgGuard -Runtime $runtime -Config $config
        Send-UgEventNotice -Config $config -Runtime $runtime -Events $events
        Start-Sleep -Seconds $poll
    }
}
finally {
    Write-UgLog -Message 'UpsGuard 退出' -Level WARN -Path $runtime.LogPath -Echo
    Close-UgRuntime -Runtime $runtime
}
