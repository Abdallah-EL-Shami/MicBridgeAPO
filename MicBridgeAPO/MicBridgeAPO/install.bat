@echo off
setlocal
echo MicBridgeAPO installer
echo.
echo Before continuing, independently verify install.ps1 publisher fingerprints using INSTALL-TRUST-AR.md.
echo Expected SHA-256: CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369
echo Expected SHA-1:   29BAC42BFC53F2586559A9B95D1FEEB658E8891A
echo The installer will re-check every PowerShell signature and the signed package manifest.
echo.
choice /C YN /N /M "Have you completed and confirmed the publisher fingerprint check? [Y/N]: "
if errorlevel 2 exit /b 2
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -PublisherSignatureVerified
set "MB_INSTALL_EXIT=%ERRORLEVEL%"
if not "%MB_INSTALL_EXIT%"=="0" (
    echo.
    echo MicBridgeAPO installation did not complete. Exit code: %MB_INSTALL_EXIT%
    echo Review Install.log and Recovery.log before retrying.
    pause
)
exit /b %MB_INSTALL_EXIT%
