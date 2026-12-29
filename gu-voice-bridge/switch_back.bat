@echo off
if not exist "%~dp0common.ps1" echo Please extract all files from the zip first. & goto end
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0switch_back.ps1" %*
:end
pause
