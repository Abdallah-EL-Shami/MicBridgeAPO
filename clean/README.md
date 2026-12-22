# MicBridgeAPO — Clean implementation workspace

This directory is the clean implementation root. The legacy implementation remains beside it for reference only.

## Current deployment state

- The clean CMake project, portable core, Windows APO target, and registered tests are built by GitHub Actions.
- The CI artifact `MicBridgeAPO-clean-update-package` contains exactly six files: `MicBridgeAPO.dll`, `MicBridgeClean.exe`, `MicBridgeDeviceManager.ps1`, `Update-MicBridge.ps1`, `Install-MicBridge.ps1`, and `Uninstall-MicBridge.ps1`.
- The legacy WinForms device manager is packaged as-is; it is launched explicitly with Windows PowerShell 5.1. UI, installer, updater, uninstaller, and backend logs are stored under `%ProgramData%\\MicBridgeAPO\\Logs`; runtime logging has no `%TEMP%` / LocalAppData fallback. No hidden launcher or execution-policy bypass is included.
- First installation copies the six approved application files into `%ProgramFiles%\\MicBridgeAPO` and creates legacy `MicBridge.ini` / global `control.ini` defaults under `%ProgramData%\\MicBridgeAPO` only when absent. It creates `%ProgramData%\\MicBridgeAPO\\Logs` and grants the built-in `Users` group Modify only on that Logs directory (inheritable by log files/subdirectories). It does not attach an APO, register COM, or create a shared runtime status file.
- No receipt, provenance, publisher-signature ceremony, or legacy security-package runtime is included.

## First installation

Run from an elevated Windows PowerShell 5.1 session with the extracted six-file package:

```powershell
powershell.exe -NoProfile -File .\\Install-MicBridge.ps1 -PackageRoot C:\\Path\\To\\ExtractedPackage
```

The installer accepts only the canonical `%ProgramFiles%\\MicBridgeAPO` target, rejects an existing installation and package reparse points, validates the exact six-file allowlist, stages and size-checks every file, then publishes the directory with a same-volume directory move. Installation creates only the two missing configuration defaults in ProgramData. It does not attach the APO, modify COM/Registry/endpoint FxProperties, or create runtime status; the APO publishes one status file per Endpoint when loaded.

## In-place update

Run from an elevated Windows PowerShell 5.1 session with the extracted six-file package:

```powershell
powershell.exe -NoProfile -File .\\Update-MicBridge.ps1 -PackageRoot C:\\Path\\To\\ExtractedPackage
```

The updater requires an existing canonical installation at `%ProgramFiles%\\MicBridgeAPO`; it never performs first installation. It validates the exact six-file package allowlist, rejects unexpected files and reparse points, stages and size-checks incoming files, and stops only known MicBridge executables in the install directory or the Windows PowerShell host whose parsed `-File` argument resolves to the installed `MicBridgeDeviceManager.ps1`.

The updater replaces only the six package-listed files. It does not delete obsolete files that are absent from the package. It does not attach/detach APOs, alter endpoint FxProperties, change COM registration, or modify ProgramData settings/device state. It initializes the shared Logs directory and writes its operational log there. Existing application files are backed up before replacement and restored if a replacement operation fails; an incomplete rollback preserves the backup directory for manual recovery.

Launch the device manager from the installed application directory:

```powershell
powershell.exe -NoProfile -File "$env:ProgramFiles\\MicBridgeAPO\\MicBridgeDeviceManager.ps1"
```

The UI invokes `MicBridgeClean.exe` beside itself and requests elevation only for the explicit attach/detach action.

## Final uninstall

Run from an elevated Windows PowerShell 5.1 session:

```powershell
powershell.exe -NoProfile -File "$env:ProgramFiles\\MicBridgeAPO\\Uninstall-MicBridge.ps1"
```

The uninstaller stops only MicBridge processes belonging to this installation, runs `MicBridgeClean.exe uninstall`, and requires a successful result. That CLI operation detaches endpoints referencing only the exact MicBridge CLSID, verifies that no such endpoint references remain, and restores the saved MicBridge COM registration baseline. Only after that succeeds does the script remove the MicBridge State directory and application directory. ProgramData\\MicBridgeAPO\\Logs are retained with their Logs-only Users Modify ACL. If detach, verification, or COM restoration fails, application files and ProgramData state remain available for recovery.

## Build and validation

GitHub Actions is the supported build path. The workflow builds the portable core and Windows APO with the WDK, runs the registered C++ and PowerShell regression tests, and publishes the six-file deployment package. The installer and uninstaller PowerShell files are also checked for syntax and lifecycle contract ordering; that static check is not a substitute for running the lifecycle on a Windows test machine.

No local build is required or used for this workflow.
