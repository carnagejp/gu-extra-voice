@echo off
set "S="
for /d %%D in ("%~dp0gu-voice-bridge-*") do if exist "%%D\uninstall.ps1" set "S=%%D\uninstall.ps1"
if not defined S echo Please extract all files from the zip first. & goto end
powershell -NoProfile -ExecutionPolicy Bypass -File "%S%" %*
:end
pause
