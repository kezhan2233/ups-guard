@echo off
rem Start UpsGuard tray app (no console window)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0src\UpsGuard.Gui.ps1"
