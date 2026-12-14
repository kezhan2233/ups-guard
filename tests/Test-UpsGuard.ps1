#Requires -Version 5.1
<#
    UpsGuard v2.1.6 回归断言（可失败 / 可红）
    运行：powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-UpsGuard.ps1
    全部在 TEMP 沙箱中进行，不触碰在役 config.json / logs / 单实例锁。
    退出码：0=全过，1=有断言失败。
#>
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\UpsGuard.Core.ps1')

$sandbox = Join-Path $env:TEMP ('upsguard-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $sandbox -Force | Out-Null
$Script:UgRoot = $sandbox
$Script:UgMutexName = 'Global\UpsGuard_TestAbandoned'

$script:Fail = 0
function Assert-True {
    param([bool]$Cond, [string]$Name)
    if ($Cond) { Write-Host "  [PASS] $Name" -ForegroundColor Green }
    else { $script:Fail++; Write-Host "  [FAIL] $Name" -ForegroundColor Red }
}

Write-Host '== 1. 续航取整（Floor，非银行家舍入）=='
Assert-True ((Format-UgLife 3599) -eq '0 小时 59 分') '3599s -> 0 小时 59 分'
Assert-True ((Format-UgLife 7199) -eq '1 小时 59 分') '7199s -> 1 小时 59 分'
Assert-True ((Format-UgLife 59) -eq '0 小时 0 分') '59s -> 0 小时 0 分'
Assert-True ((Format-UgLife -1) -eq '未知') '-1 -> 未知'

Write-Host '== 2. 原子写与 .bak 备份 =='
$cfgPath = Join-Path $sandbox 'config.json'
$c1 = Get-UgDefaultConfig; $c1.DelayBeforeShutdownSeconds = 100
Save-UgConfig -Config $c1 -Path $cfgPath
$c2 = Get-UgDefaultConfig; $c2.DelayBeforeShutdownSeconds = 200
Save-UgConfig -Config $c2 -Path $cfgPath
Assert-True ((Get-UgConfig -Path $cfgPath).DelayBeforeShutdownSeconds -eq 200) '主配置 = 新值 200'
Assert-True ((Get-Content -LiteralPath ($cfgPath + '.bak') -Raw -Encoding UTF8 | ConvertFrom-Json).DelayBeforeShutdownSeconds -eq 100) '.bak = 上一份好配置 100'
Assert-True (-not (Test-Path -LiteralPath ($cfgPath + '.tmp'))) '无 .tmp 残留'

Write-Host '== 3. 越界钳制与类型纠正 =='
$bad = Get-UgDefaultConfig
$bad.PollIntervalSeconds = 0; $bad.DelayBeforeShutdownSeconds = 5; $bad.BatteryThresholdPercent = 99
$bad.ForceCloseApps = 'false'
Save-UgConfig -Config $bad -Path $cfgPath
$got = Get-UgConfig -Path $cfgPath
Assert-True ($got.PollIntervalSeconds -eq 1) '轮询 0 -> 1'
Assert-True ($got.DelayBeforeShutdownSeconds -eq 10) '宽限 5 -> 10'
Assert-True ($got.BatteryThresholdPercent -eq 80) '阈值 99 -> 80'
Assert-True ($got.ForceCloseApps -eq $false) '字符串 "false" -> 布尔 false'

Write-Host '== 4. 坏配置恢复链 =='
[System.IO.File]::WriteAllText($cfgPath, '{ broken json')
$got = Get-UgConfig -Path $cfgPath
Assert-True ($got.DelayBeforeShutdownSeconds -eq 200) '主损坏 -> 从 .bak 恢复 200'
Assert-True ($got.DryRun -eq $false) '恢复成功不强制演练'
Remove-Item -LiteralPath ($cfgPath + '.bak') -Force
[System.IO.File]::WriteAllText($cfgPath, '{ broken json')
$got = Get-UgConfig -Path $cfgPath
Assert-True ($got.DryRun -eq $true) '主+备份全坏 -> 强制演练（拒绝真关机）'

Write-Host '== 5. 遗弃互斥锁接管 =='
# 子进程持锁后直接退出 = 锁被遗弃（PS5.1 脚本块线程委托会崩进程，不能用来模拟）
$childCmd = "`$m = New-Object System.Threading.Mutex(`$true, 'Global\UpsGuard_TestAbandoned')"
[void](Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $childCmd) -PassThru -Wait)
$rt = New-UgRuntime -Config (Get-UgDefaultConfig) -LogPath (Join-Path $sandbox 't.log')
Initialize-UgRuntime -Config (Get-UgDefaultConfig) -Runtime $rt
Assert-True ($rt.GuardActive -eq $true) '上一任崩溃遗弃锁后，新实例接管守护'
Close-UgRuntime -Runtime $rt

Write-Host '== 6. 状态机（模拟断电 + 强制演练）=='
$cfg = Get-UgDefaultConfig
$cfg.DelayBeforeShutdownSeconds = 10; $cfg.PollIntervalSeconds = 1
$rt = New-UgRuntime -Config $cfg -LogPath (Join-Path $sandbox 't.log')
$rt.Simulate = $true; $rt.DryRun = $true
Initialize-UgRuntime -Config $cfg -Runtime $rt -SkipMutex
$ev = Step-UgGuard -Runtime $rt -Config $cfg
Assert-True (@($ev | Where-Object { $_.Type -eq 'AcLost' }).Count -eq 1) '断电事件 AcLost'
$rt.OnBatterySince = (Get-Date).AddSeconds(-30)
$ev = Step-UgGuard -Runtime $rt -Config $cfg
Assert-True (@($ev | Where-Object { $_.Type -eq 'Shutdown' }).Count -eq 1) '超宽限期触发 Shutdown'
Assert-True ($rt.ShutdownIssued -eq $true) 'ShutdownIssued 置位'
Assert-True ((Get-Content -LiteralPath (Join-Path $sandbox 'logs\upsguard.log') -Raw -Encoding UTF8) -match '\[DryRun\]') '演练只写日志不真关机'
$rt.CancelRequested = $true
$ev = Step-UgGuard -Runtime $rt -Config $cfg
Assert-True (@($ev | Where-Object { $_.Type -eq 'Cancelled' }).Count -eq 1) '手动取消事件 Cancelled'
Assert-True ($rt.Suppressed -eq $true) '取消后进入抑制态'
$rt.Simulate = $false
$ev = Step-UgGuard -Runtime $rt -Config $cfg
Assert-True (@($ev | Where-Object { $_.Type -eq 'AcRestored' }).Count -eq 1) '来电事件 AcRestored'
Assert-True ($rt.Suppressed -eq $false) '来电后重新武装'
Close-UgRuntime -Runtime $rt

Write-Host '== 7. 心跳文件 =='
Assert-True (Test-Path -LiteralPath (Join-Path $sandbox 'logs\guard.heartbeat')) '守护心跳文件生成'

Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($script:Fail -gt 0) { Write-Host ("{0} 条断言失败" -f $script:Fail) -ForegroundColor Red; exit 1 }
Write-Host '全部断言通过' -ForegroundColor Green
exit 0