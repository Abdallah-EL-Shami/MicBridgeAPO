# APO activation audit

Branch: `integration/sonnet-core-review`

## Scope

This pass isolates Windows Audio Engine activation from the UDP/ReaStream runtime. The source reviewed is the current `src/MicBridgeAPO.cpp`; this document does not claim that activation has been fixed or that the APO has run inside `audiodg.exe`.

## Confirmed from the current source

- The COM class factory exports `DllGetClassObject` and `DllCanUnloadNow`; the x64 DLL was previously loadable and its class factory could create both `IUnknown` and `IAudioProcessingObject` in a standalone PowerShell test.
- `QueryInterface` exposes the four core interfaces expected of a system-effects APO: `IAudioProcessingObject`, `IAudioProcessingObjectConfiguration`, `IAudioProcessingObjectRT`, and `IAudioSystemEffects`.
- `GetRegistrationProperties` allocates and returns one `APO_REG_PROPERTIES` record. It reports one interface IID, `IAudioProcessingObject`.
- `Initialize` currently returns `S_OK` without validating or recording the initialization payload.
- `IsInputFormatSupported` accepts validated PCM 8/16/24/32-bit and IEEE Float32/Float64 inputs; `IsOutputFormatSupported` requires Float32 output. The input/output pair must retain matching sample rate and channel count.
- `LockForProcess` validates each connection descriptor, the supported input encoding, Float32 output, matching rate/channel layout, and frame bounds. It allocates the input-conversion scratch buffer before real-time processing, then calls `StartBridge`.
- The first normal log line is written from `StartBridge`, which is called by `LockForProcess`. There is no stage logging in DLL entry, class creation, `Initialize`, or either format-negotiation method.
- `Log` silently returns if it cannot open the ProgramData log file. Therefore an empty log does not prove that the DLL was never loaded; it also fits an earlier activation failure or a log-access/path failure.
- The real-time `APOProcess` currently performs only memory copies/loops/atomics and signals an event; it does not write the log file. Keep all diagnostic file I/O out of `APOProcess`.

## What Windows activation monitoring tells us

Microsoft documents that the Audio Engine tracks failures from `CoCreateInstance`, `IsInputFormatSupported`, `IsOutputFormatSupported`, and `LockForProcess`. A successful `LockForProcess` is a strong indication that the APO entered the graph. This makes the current logging gap important: we cannot tell which of these stages is failing from the existing empty log.

References:
- Microsoft, Implementing Audio Processing Objects: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects
- Microsoft, APO_REG_PROPERTIES: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/ns-audioenginebaseapo-apo_reg_properties
- Microsoft, IAudioProcessingObjectRT::APOProcess: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/nf-audioenginebaseapo-iaudioprocessingobjectrt-apoprocess


## Additional endpoint-registration finding

The current experimental installer writes the direct `PKEY_FX_EndpointEffectClsid` property (property `{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},7`) and preserves/initializes `PKEY_FX_Association` (property key `,0`) to the existing value or `KSNODETYPE_ANY` when absent.

Microsoft's APO registration guidance says the association is compared with the KS pin-category GUID and that a custom APO must explicitly declare its compatible KS node type. The documented wildcard value `KSNODETYPE_ANY` is the null GUID `{00000000-0000-0000-0000-000000000000}`. The installer omission is therefore a concrete registration gap to investigate; it is not yet proven to be the cause on this specific USB endpoint.

The new read-only script `tools/Inspect-ApoEndpoint.ps1` reports the endpoint's effect CLSID, association, SysFx-disable value, COM registration, OS build, and whether `MicBridgeAPO.dll` appears in any running `audiodg.exe` module list. It does not change the machine.

References:
- Microsoft, PKEY_FX_EndpointEffectClsid: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/pkey-fx-endpointeffectclsid
- Microsoft, Implementing Audio Processing Objects (APO registration, association, and failure monitoring): https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects

## Installer registration correction (source change; not yet machine-tested)

The installer preserves `PKEY_FX_Association` (property `{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},0`), using the existing value or `KSNODETYPE_ANY` (`{00000000-0000-0000-0000-000000000000}`) when absent. In this experiment it writes MicBridge to the direct `PKEY_FX_EndpointEffectClsid` property and does not add MicBridge to the composite list. The original direct value and composite baseline remain part of the rollback/uninstall state. This is a registration experiment, not proof that Windows will activate the APO on this endpoint.

Backup/rollback behavior was updated:
- New backups preserve the endpoint's pre-existing association value.
- Existing legacy `backup.json` files are migrated before the installer overwrites the association, preserving the value currently present.
- The uninstaller restores a prior association or removes only the value introduced by this installer.
- A created `FxProperties` key is removed only when empty; it is no longer recursively deleted with unrelated properties.

A static PowerShell check (`tools/Test-ApoInstallerRegistration.ps1`) is now part of the Windows build workflow. These checks validate installer/uninstaller source invariants only; they do not execute registry changes or prove Audio Engine activation.

## Next engineering step

1. Add non-real-time, stage-specific diagnostics to class factory creation, `Initialize`, format negotiation, `LockForProcess`, and `UnlockForProcess`. Record HRESULTs, format tag/subformat, sample rate, channel count, bit depth, frame count, and whether the log open succeeded. Add `OutputDebugStringW/A` fallback so a file ACL/path problem cannot erase all evidence.
2. Harden pointer/descriptor validation in `LockForProcess` and format methods, returning documented failure HRESULTs rather than dereferencing malformed descriptors.
3. Build a small x64 diagnostic executable that calls `GetRegistrationProperties`, checks all expected interface QIs, supplies valid and invalid media types, and exercises `Initialize`/format negotiation. This is a unit/COM diagnostic only; it cannot substitute for a real Audio Engine activation test.
4. Only after those checks, investigate endpoint property-store selection, protected-audio policy, and actual `audiodg.exe` module loading on the user's Windows machine.

## Not changed in this pass

No APO source, installer, registry, or device settings have been modified. The existing installation should remain untouched. The UDP worker lifecycle, ReaStream packet semantics, and DSP integration are separate follow-up tasks and are not activation fixes.


## Optional auxiliary-input interface request

The observed IID `{4CEB0AAB-FA19-48ED-A857-87771AE1B768}` is `IApoAuxiliaryInputConfiguration`, an optional API for auxiliary streams used by scenarios such as AEC reference input. Microsoft lists Windows 10 build 20348 as its minimum supported client. The investigated target is build 19045, so `E_NOINTERFACE` is expected there. MicBridge is not an AEC APO and has no auxiliary input to add; this IID is not one of the four core interfaces required for the current endpoint-effect path. Do not add a stub implementation merely to make this optional query return `S_OK`. [Microsoft documentation](https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/nn-audioenginebaseapo-iapoauxiliaryinputconfiguration).

## Dynamic CRT deployment prerequisite

The APO is built with `/MD`, and the verified PE import table includes `VCRUNTIME140.dll`, `VCRUNTIME140_1.dll`, `MSVCP140.dll`, and Universal CRT API-set imports. The installer therefore checks for the x64 VC runtime DLLs and `ucrtbase.dll` in the Windows system directory before elevation or any installation mutation. If absent, install the official Microsoft Visual C++ 2015-2022 Redistributable (x64) first. The uninstaller does not remove this shared Microsoft runtime.