@echo off
rem opens your own voice table; it stays when the bridge is updated
if "%EXTRA_VOICE_HOME%"=="" set "EXTRA_VOICE_HOME=%USERPROFILE%\ExtraVoice"
if not exist "%EXTRA_VOICE_HOME%\gu" mkdir "%EXTRA_VOICE_HOME%\gu"
if not exist "%EXTRA_VOICE_HOME%\gu\my_voices.tsv" copy "%~dp0my_voices_template.tsv" "%EXTRA_VOICE_HOME%\gu\my_voices.tsv" >nul
start "" notepad "%EXTRA_VOICE_HOME%\gu\my_voices.tsv"
