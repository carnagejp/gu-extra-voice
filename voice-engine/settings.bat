@echo off
rem opens the settings that stay when the engine is updated
"%~dp0voice_engine.exe" status >nul 2>nul
if "%EXTRA_VOICE_HOME%"=="" set "EXTRA_VOICE_HOME=%USERPROFILE%\ExtraVoice"
start "" notepad "%EXTRA_VOICE_HOME%\engine_settings.txt"
