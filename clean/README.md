# MicBridgeAPO — Clean implementation workspace

This directory is the clean implementation root. The legacy implementation remains beside it for reference only.

## Current deployment state

- The clean CMake project, portable core, Windows APO target, and registered tests are built by GitHub Actions.
- The CI artifact `MicBridgeAPO-clean-update-package` contains exactly four files: `MicBridgeAPO.dll`, `MicBridgeClean.exe`, `MicBridgeDeviceManager.ps1`, and `Update-MicBridge.ps1`.
- The legacy WinForms device manager is packaged as-is; it is launched explicitly with Windows PowerShell 5.1. No hidden launcher or execution-policy bypass is included.
- There is not yet a clean first-install workflow or final-uninstall workflow. Do not treat this update artifact as a complete installer/uninstaller.
- No receipt, provenance, publisher-signature ceremony, or legacy security-package runtime is included.

## In-place update

Run from an elevated Windows PowerShell 5.1 session with the extracted four-file package:

```powershell
powershell.exe -NoProfile -File .\Update-MicBridge.ps1 -PackageRoot C:\Path\To\ExtractedPackage
```

The updater requires an existing canonical installation at `%ProgramFiles%\MicBridgeAPO`; it never performs first installation. It validates the exact four-file package allowlist, rejects unexpected files and reparse points, stages and size-checks incoming files, and stops only known MicBridge executables in the install directory or the Windows PowerShell host whose parsed `-File` argument resolves to the installed `MicBridgeDeviceManager.ps1`.

The updater replaces only the four package-listed files. It does not delete obsolete files that are absent from the package. It does not attach/detach APOs, alter endpoint FxProperties, change COM registration, or touch ProgramData baseline/state/logs. Existing application files are backed up before replacement and restored if a replacement operation fails; an incomplete rollback preserves the backup directory for manual recovery.

Launch the device manager from the installed application directory:

```powershell
powershell.exe -NoProfile -File "$env:ProgramFiles\MicBridgeAPO\MicBridgeDeviceManager.ps1"
```

The UI invokes `MicBridgeClean.exe` beside itself and requests elevation only for the explicit attach/detach action.

## Build

GitHub Actions is the supported build path for this project. The workflow configures and builds the portable core and Windows APO with the WDK, then runs the registered tests and publishes the artifacts.

## Remaining deployment work

- Add and test a simple first-install path that installs application files without automatically applying the APO.
- Add and test a final-uninstall path that detaches only endpoints referencing the MicBridge CLSID, verifies no MicBridge endpoint references remain, restores the saved MicBridge COM registration baseline, and only then removes application-owned files/state.
- Decide and test the explicit policy for obsolete application files during in-place updates. The current updater intentionally replaces only its four-file allowlist and leaves other files untouched.
