@echo off
rem UpsGuard installer
rem The console window closes immediately; everything happens in dialogs.
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0Install-UpsGuard.ps1" -Mode System -Silent
exit
