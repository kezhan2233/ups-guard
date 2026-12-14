@echo off
rem Apply UpsGuard power policy (sleep / hibernate) - requires admin
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\UpsGuard.Cli.ps1" -PowerApply
echo.
pause
