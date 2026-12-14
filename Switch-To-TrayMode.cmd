@echo off
setlocal
cd /d "%~dp0"
rem ============================================================
rem  Switch to TRAY mode:
rem    1) remove the SYSTEM scheduled task (needs UAC, one time)
rem    2) open the visible UpsGuard window
rem    3) enable auto start at logon
rem  Mainly for people who want a window instead of a headless task.
rem ============================================================

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator rights to remove the scheduled task...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList 'elevated' -Verb RunAs -Wait"
    goto startgui
)

rem --- admin branch: remove the SYSTEM task, then leave ---
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-UpsGuard.ps1" -Uninstall -NoPrompt
if /i "%~1"=="elevated" exit /b 0

:startgui
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0src\UpsGuard.Gui.ps1" -AutoStart
exit
