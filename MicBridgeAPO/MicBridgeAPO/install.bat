@echo off
setlocal
echo MicBridge publisher verification is required before setup.
echo Inspect install.ps1 with Get-AuthenticodeSignature and compare its signer
echo thumbprint with the independently published MicBridge release fingerprint.
set /p "CONFIRM=Have you independently verified the publisher and fingerprint? (Y/N): "
if /I not "%CONFIRM%"=="Y" (
  echo Setup cancelled. No installation or APO binding was attempted.
  exit /b 2
)
echo Preparing MicBridge application and desktop shortcuts...
powershell.exe -NoProfile -ExecutionPolicy AllSigned -File "%~dp0install.ps1" -PublisherSignatureVerified -ApplicationSetupOnly
set "RESULT=%ERRORLEVEL%"
if not "%RESULT%"=="0" (
  echo MicBridge application setup failed. Review the error above.
)
exit /b %RESULT%
