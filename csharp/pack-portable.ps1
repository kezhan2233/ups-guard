<#
    pack-portable.ps1 —— 把 dist\UpsGuard.exe 打成免安装绿色包（目录 + zip）

    用法：powershell -NoProfile -ExecutionPolicy Bypass -File csharp\pack-portable.ps1
    产物：dist\UpsGuard-Portable\ 与 dist\UpsGuard-Portable-<版本>.zip

    版本号取自 exe 的 FileVersion（3.0.1.0 -> 3.0.1），不写死，避免和程序版本脱节。
    模板在 csharp\packaging\，改说明或默认配置改那里即可，本地与 CI 走同一份。
#>
[CmdletBinding()]
param(
    [string]$Exe
)

$ErrorActionPreference = 'Stop'
if (-not $Exe) { $Exe = Join-Path $PSScriptRoot '..\dist\UpsGuard.exe' }

if (-not (Test-Path -LiteralPath $Exe)) {
    throw "找不到 exe：$Exe（先跑 csharp\build.cmd）"
}
$Exe = (Resolve-Path -LiteralPath $Exe).Path
$dist = Split-Path -Parent $Exe

$fileVersion = (Get-Item -LiteralPath $Exe).VersionInfo.FileVersion
if (-not $fileVersion) { throw "读不到 $Exe 的版本信息" }
$shortVersion = (($fileVersion -split '\.')[0..2]) -join '.'

$pkgName = 'UpsGuard-Portable'
$pkg = Join-Path $dist $pkgName
$zip = Join-Path $dist ("UpsGuard-Portable-$shortVersion.zip")

if (Test-Path -LiteralPath $pkg) { Remove-Item -LiteralPath $pkg -Recurse -Force }
New-Item -ItemType Directory -Path $pkg -Force | Out-Null

Copy-Item -LiteralPath $Exe -Destination (Join-Path $pkg 'UpsGuard.exe') -Force

$template = Join-Path $PSScriptRoot 'packaging'
$map = @(
    @{ From = 'config.json';   To = 'config.json' },
    @{ From = '使用说明.txt';   To = '使用说明.txt' },
    @{ From = 'install.cmd';   To = '安装开机守护.cmd' },
    @{ From = 'uninstall.cmd'; To = '卸载开机守护.cmd' },
    @{ From = 'status.cmd';    To = '查看守护状态.cmd' }
)
foreach ($m in $map) {
    $src = Join-Path $template $m.From
    if (-not (Test-Path -LiteralPath $src)) { throw "模板缺失：$src" }
    Copy-Item -LiteralPath $src -Destination (Join-Path $pkg $m.To) -Force
}

# 启动器保持纯 ASCII，避免 cmd 在不同代码页下乱码
foreach ($c in '安装开机守护.cmd', '卸载开机守护.cmd', '查看守护状态.cmd') {
    $bytes = [System.IO.File]::ReadAllBytes((Join-Path $pkg $c))
    $bad = ($bytes | Where-Object { $_ -gt 127 }).Count
    if ($bad -gt 0) { throw "$c 含 $bad 个非 ASCII 字节，cmd 可能乱码" }
}

if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
Compress-Archive -Path (Join-Path $pkg '*') -DestinationPath $zip -CompressionLevel Optimal -Force

$exeSize = (Get-Item -LiteralPath (Join-Path $pkg 'UpsGuard.exe')).Length
$zipSize = (Get-Item -LiteralPath $zip).Length
$files = (Get-ChildItem -LiteralPath $pkg -File | Measure-Object).Count

Write-Host "包目录 : $pkg （$files 个文件）"
Write-Host "压缩包 : $zip （$zipSize 字节）"
Write-Host "版本   : $fileVersion  exe $exeSize 字节"
Write-Host "SHA256 : $((Get-FileHash -LiteralPath (Join-Path $pkg 'UpsGuard.exe') -Algorithm SHA256).Hash)"