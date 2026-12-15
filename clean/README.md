# MicBridgeAPO — Clean implementation workspace

This directory is the clean implementation root. The legacy implementation remains beside it for reference only.

## Current state

- Clean CMake project and portable core test target exist.
- No legacy installer, uninstaller, receipt, provenance, bootstrap, or package runtime code is linked here.
- Windows APO is deliberately not enabled until its WDK dependencies, COM contract, PE settings, and deployment/signing requirements have been ported and verified.
- This scaffold does not install anything and does not modify Windows.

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
- `src/diagnostics`: non-blocking diagnostic handoff and rolling logs.
- `installer`: simple app install/update/final uninstall.
- `tests`: portable tests and Windows integration fixtures.

See `../architecture/REBUILD_PLAN.md` and `../architecture/LEGACY_FUNCTION_MAP.md`.
