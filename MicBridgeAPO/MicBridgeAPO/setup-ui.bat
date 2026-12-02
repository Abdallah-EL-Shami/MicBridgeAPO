@echo off
setlocal
echo Starting the signed MicBridge UI-only setup. No APO binding or audio-device changes will be performed.
powershell.exe -NoProfile -ExecutionPolicy AllSigned -File "%~dp0install.ps1" -ApplicationSetupOnly
exit /b %ERRORLEVEL%
