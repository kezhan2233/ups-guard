@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\UpsGuard.Cli.ps1" -Status
echo.
pause >nul
