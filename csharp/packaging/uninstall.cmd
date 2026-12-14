@echo off
rem UpsGuard - remove the boot-time SYSTEM task (UAC will prompt)
cd /d "%~dp0"
start /wait "" "UpsGuard.exe" --uninstall
echo.
echo Finished. Press any key to close.
pause >nul