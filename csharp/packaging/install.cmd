@echo off
rem UpsGuard - install boot-time SYSTEM task (UAC will prompt)
cd /d "%~dp0"
start /wait "" "UpsGuard.exe" --install
echo.
echo Finished. Press any key to close.
pause >nul