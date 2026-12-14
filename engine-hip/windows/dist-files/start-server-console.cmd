@echo off
rem Start the Qwen4 engine server in a console window (no tray).  Usage: start-server-console.cmd [MTP] [Port]
set MTP=%1
set PORT=%2
if "%MTP%"=="" set MTP=1
if "%PORT%"=="" set PORT=8085
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start-server-console.ps1" -Mtp %MTP% -Port %PORT%
if errorlevel 1 pause
