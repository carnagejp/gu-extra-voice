@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0dict.ps1" open -Ask
pause
