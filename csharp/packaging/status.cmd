@echo off
rem UpsGuard - show whether the guard is actually running
cd /d "%~dp0"
start /wait "" "UpsGuard.exe" --status
echo.
pause >nul