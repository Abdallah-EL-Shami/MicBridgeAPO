@echo off
setlocal
echo Review INSTALL-TRUST-AR.md and manually verify the publisher before continuing.
echo Expected signer SHA-256: CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369
echo Expected signer SHA-1:   29BAC42BFC53F2586559A9B95D1FEEB658E8891A
set "MB_TRUST_CONFIRM="
set /p "MB_TRUST_CONFIRM=After independently comparing both fingerprints, type YES to continue: "
if /I not "%MB_TRUST_CONFIRM%"=="YES" (
  echo Publisher verification was not confirmed. Installation cancelled.
  exit /b 2
)
powershell.exe -NoProfile -ExecutionPolicy AllSigned -File "%~dp0install.ps1" -PublisherSignatureVerified
exit /b %ERRORLEVEL%
