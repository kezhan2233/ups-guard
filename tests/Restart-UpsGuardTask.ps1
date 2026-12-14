# 提权重启 UpsGuard 计划任务（供 UAC 子进程使用），结果写 logs\restart-result.txt
# 用原生 schtasks.exe：不依赖 ScheduledTasks 模块（提权子进程继承的 PSModulePath 可能缺系统模块路径）
$ErrorActionPreference = 'Stop'
$res = Join-Path (Split-Path -Parent $PSScriptRoot) 'logs\restart-result.txt'
try {
    $end = & schtasks.exe /end /tn 'UpsGuard' 2>&1
    Start-Sleep -Seconds 2
    $run = & schtasks.exe /run /tn 'UpsGuard' 2>&1
    Start-Sleep -Seconds 3
    $q = & schtasks.exe /query /tn 'UpsGuard' /fo LIST 2>&1
    (@("end: $end", "run: $run", '--- query ---') + $q) | Set-Content -LiteralPath $res -Encoding UTF8
    exit 0
} catch {
    ('ERROR: ' + $_.Exception.Message) | Set-Content -LiteralPath $res -Encoding UTF8
    exit 1
}