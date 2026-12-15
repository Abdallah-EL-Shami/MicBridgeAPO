# Legacy Function Map — Initial Pass

Source snapshot: `rebuild/windows10-clean-baseline-2982` at `9ff23a78fd9f0ea28dbd8092faf30173feeb8d67`.

This is an initial map, not approval to copy files wholesale. Every reusable unit must be isolated from legacy lifecycle, storage, and trust assumptions before porting.

## Confirmed source candidates

| Legacy source | Useful responsibility | Required treatment |
|---|---|---|
| `MicBridgeAPO/src/MicBridgeAPO.cpp` | APO COM object, format validation, audio processing, ReaStream transport, diagnostic events | Extract APO core; remove ProgramData path/config assumptions; ensure no blocking disk/network work in real-time callbacks; validate transport behavior independently. |
| `MicBridgeAPO/src/MicBridgeAPO.def` | COM DLL exports | Reuse only after checking exports against the final APO COM implementation. |
| `MicBridgeAPO/CMakeLists.txt` | WDK discovery/link requirements, C++17 and static CRT setup, APO COM smoke-test concept | Rebuild as a minimal top-level CMake project. Exclude bootstrap targets and legacy trust tests. Add explicit no-embedded-manifest linker configuration and PE verification. |
| `MicBridgeAPO/MicBridgeDeviceManager.ps1` | WinForms device UI, endpoint discovery, checkbox styling, visual design | Separate UI from mutation logic. Discovery prototype is read-only; implement explicit attach/remove through a dedicated Windows adapter. Replace ProgramData logging. |
| `MicBridgeAPO/MicBridgeUI.ps1` | Legacy UI entry point | Do not carry forward as an architectural dependency; replace with a clean app entry point. |
| `MicBridgeAPO/MicBridge.ini` | Existing bridge configuration shape | Review fields and defaults; define a versioned app-owned configuration location outside ProgramData. |

## Confirmed legacy mechanisms to exclude

- Bootstrap executable and fail-closed bootstrap trust path.
- Receipt, provenance, publisher pinning, component-manifest, and application/APO receipt handoff layers.
- Package-folder runtime and package-copy activation.
- Installer mutation/recovery journals and broad transaction orchestration.
- Existing install/uninstall scripts as implementation templates; they are coupled to the excluded architecture.
- ProgramData-based app and APO log/config destinations.

## Build observations

The legacy CMake file currently builds the APO DLL and also contains a bootstrap executable and bootstrap tests. The APO target locates WDK headers/libraries dynamically and links the CBaseAudioProcessingObject, audiomediatypecrt, and AudioEng libraries. It also builds core, UDP, and COM smoke tests. The new build should retain only verified APO dependencies and useful tests, then add PE inspection and manifest checks.

## Open technical work before porting

1. Read the complete APO implementation and identify real-time callbacks, worker/network threads, synchronization, configuration reads, and every log call.
2. Identify the exact UI methods that only enumerate/select endpoints versus any methods that write FxProperties or register COM.
3. Trace the actual Windows values the new attach/remove operation must modify; baseline scope must be derived from those writes, not copied from old snapshots.
4. Verify APO registration/deployment requirements for supported Windows versions and the correct signing/catalog package.
5. Decide whether the UI remains PowerShell WinForms or moves to a native app shell. Preserve the agreed UI appearance either way.
6. Establish test seams so baseline capture/restore can be tested against temporary fixtures without touching the user's Windows installation.

## Porting rule

Move the smallest cohesive unit that provides a required behavior. Do not move its old installer, receipt, path, or trust dependencies with it. Record each dependency and its replacement before adding that unit to the clean build.
