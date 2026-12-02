@echo off
setlocal
echo Preparing MicBridge application and desktop shortcuts...
powershell.exe -NoProfile -ExecutionPolicy AllSigned -File "%~dp0setup.ps1"
set "RESULT=%ERRORLEVEL%"
if not "%RESULT%"=="0" (
  echo MicBridge application setup failed. Review Setup.log or the error above.
)
exit /b %RESULT%
