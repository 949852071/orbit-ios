@echo off
rem Orbit bridge launcher for Windows (double-click)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start-bridge.ps1" %*
pause
