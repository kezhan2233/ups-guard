@echo off
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\UpsGuard.Cli.ps1" -CancelPending
timeout /t 5 >nul
