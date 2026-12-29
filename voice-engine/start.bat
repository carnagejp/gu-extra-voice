@echo off
if not exist "%~dp0get_models.ps1" echo Please extract all files from the zip first. & goto failed
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0get_models.ps1" || goto failed
"%~dp0voice_engine.exe" start || goto failed
timeout /t 3 >nul
exit /b 0
:failed
pause
exit /b 1
