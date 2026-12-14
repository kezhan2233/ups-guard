@echo off
title UpsGuard Drill - no real shutdown
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\UpsGuard.Cli.ps1" -SimulateBattery -ForceDryRun -ConfigPath "%~dp0config.demo.json"
echo.
echo Drill finished. Press any key to close.
pause >nul
