@echo off
rem Qwen4 engine self-test & benchmark. Uses the running server (tray) or starts a temporary one.
rem   benchmark.cmd            full run (~2-3 min)
rem   benchmark.cmd -Quick     greedy speed only (~1 min)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0benchmark.ps1" -Pause %*
