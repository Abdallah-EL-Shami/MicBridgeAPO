# MicBridgeAPO — Clean implementation workspace

This directory is the clean implementation root. The legacy implementation remains beside it for reference only.

## Current state

- Clean CMake project and portable core test target exist.
- No legacy installer, uninstaller, receipt, provenance, bootstrap, or package runtime code is linked here.
- Windows APO is deliberately not enabled until its WDK dependencies, COM contract, PE settings, and deployment requirements have been ported and verified.
- The clean updater is a separate in-place file publisher. It does not attach/detach APOs, alter COM registration, or touch ProgramData.
- The updater requires an existing canonical installation at `%ProgramFiles%\\MicBridgeAPO`; it does not perform first installation or final uninstall.

## In-place update

Run from an elevated PowerShell session with a fully staged package directory:

```powershell
powershell.exe -NoProfile -File clean/installer/Update-MicBridge.ps1 -PackageRoot C:\\Path\\To\\StagedPackage
```

The updater stages and size-checks incoming files before changing the installed application. It stops only known MicBridge executables whose executable paths are inside the canonical install directory, then replaces package-listed files. Existing ProgramData state/logs, endpoint FxProperties, APO links, and the MicBridge COM registration are outside the update operation. It does not delete obsolete files absent from the new package.

If a file replacement fails, already replaced files are restored from the temporary sibling backup. The updater is not yet wired to a release installer or package generator; the current CI artifact remains the APO DLL and command-line tool.

## Build portable foundation

```powershell
cmake -S clean -B clean/build -DMICBRIDGE_BUILD_TESTS=ON
cmake --build clean/build --config Release
ctest --test-dir clean/build -C Release --output-on-failure
```

## Planned modules

- `src/apo`: APO COM object and real-time processing.
- `src/device`: endpoint discovery and explicit attach/remove.
- `src/app`: lifecycle and configuration.
- `src/ui`: agreed two-tab UI.
- `src/platform/windows`: narrow Windows API adapters and baseline storage.
- `src/diagnostics`: existing diagnostic log behavior.
- `installer`: simple app install/update/final uninstall.
- `tests`: portable tests and Windows integration fixtures.
