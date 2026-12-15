# Legacy operational function map (clean rebuild)

This document records the read-only review of the legacy implementation. It is a source map for the clean implementation, not a port of the legacy installer/uninstaller.

## Scope boundary

Port only the Windows audio operations required by the application:
- enumerate capture endpoints and identify the selected endpoint;
- capture the original endpoint values once;
- register the MicBridge APO COM metadata needed by Windows;
- attach MicBridge to one selected endpoint;
- detach MicBridge from one selected endpoint while preserving unrelated APO entries;
- restore the original endpoint values on final application removal.

Do **not** port:
- publisher/bootstrap/signature checks, package manifests or provenance;
- any install/APO/application receipts, receipt inventory or receipt selection;
- ownership proofs, authorization gates or legacy audit frameworks;
- recovery/transaction journals, mutation journals, replay machinery or operation locks;
- ACL capture or ACL mutation (SDDL, TakeOwnership, Restore privileges, Grant-Key, icacls);
- the legacy ProgramData state/log layout or package-folder runtime model.

The new implementation must not depend on any of those systems.

## Existing legacy behavior found

### Endpoint discovery and identity

Source: `MicBridgeDeviceManager.ps1` and `install.ps1`.

- Device Manager already enumerates capture endpoints, displays endpoint identity/name/state, and resolves EndpointId to the MMDevices capture registry GUID.
- `ConvertTo-MBMMDeviceCaptureRegistryId` validates the canonical Windows capture EndpointId form `{0.0.1.XXXXXXXX}.{GUID}` and returns the GUID in brace format.
- `install.ps1` resolves the exact selected EndpointId first, otherwise filters by name and prompts only when multiple candidates remain.
- The clean branch already contains `clean/src/device/capture_endpoint_enumerator.*`; reuse it rather than writing another enumerator.
- Before mutation, re-check that the selected endpoint is still active and that its registry identity still matches the selected EndpointId.

### Per-endpoint registry values

Source: `install.ps1`, endpoint write section; `uninstall.ps1`, endpoint restore section.

Registry root:
`HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture\\{DeviceGuid}\\FxProperties`

Known property names under property-set GUID `{d04e05a6-594b-4fb6-a80d-01af5eed7d1d}`:

| Value name suffix | Meaning | Registry type | Legacy behavior |
|---|---|---|---|
| `,0` | PKEY_FX_Association | REG_SZ | Preserve the existing value; if absent, write KSNODETYPE_ANY `{00000000-0000-0000-0000-000000000000}`. |
| `,7` | PKEY_FX_EndpointEffectClsid | REG_SZ | Current installer does not write it; it is read/preserved as legacy state. |
| `,15` | PKEY_CompositeFX_EndpointEffectClsid | REG_MULTI_SZ | Append MicBridge CLSID once while retaining the existing APO list. |

MicBridge CLSID: `{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}`.

APO interface IID: `{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}`.

Attach behavior to retain:
1. Capture the original existence, registry type and data for the three known values before the first change.
2. Reject an existing CompositeFX value if it is not REG_MULTI_SZ; do not overwrite malformed data.
3. Write Association as REG_SZ using its previous non-empty value, or KSNODETYPE_ANY when it was absent.
4. Build CompositeFX from the endpoint's live current list, not from a stale baseline. Remove duplicate occurrences of MicBridge CLSID, then append it once. Preserve every other entry and its order.
5. Read back and compare both registry types and data after writing.
6. Do not modify the legacy `,7` value during normal attach.

Detach behavior to retain:
1. Remove only MicBridge CLSID from the current CompositeFX list; keep vendor/third-party entries added after attach.
2. Restore original CompositeFX absence only when it was originally absent and the live list has returned to the original baseline; otherwise retain the remaining list as REG_MULTI_SZ.
3. Restore Association only if it still equals the value MicBridge wrote (previous value or KSNODETYPE_ANY). Restore its original value/type when it existed; otherwise delete only that value.
4. Do not remove the FxProperties key recursively. Remove it only when the original baseline proves MicBridge created it and it is now empty.
5. Preserve unrelated values and subkeys.
6. Verify the resulting state.

### Original baseline semantics

Legacy source: `install.ps1` creates:
- `install-baseline-v2.json` (one selected endpoint only), with:
  - `DeviceId`
  - `PrevEndpointEffect`
  - `PrevFxAssociation`
  - `CreatedFx`
  - `DevKeySddl`, `FxKeySddl` (ACL fields; explicitly excluded from clean port)
  - COM registration snapshot metadata and export paths (COM pre-state only; do not port legacy file format).
- `install-composite-baseline-v2.json` with `DeviceId`, `Exists`, `Kind`, `Value`; it records whether CompositeFX existed and the original REG_MULTI_SZ list.

The legacy helper `Get-RegistryValueSnapshot` captures key existence, value existence, exact RegistryValueKind and data; `Restore-RegistryValueSnapshot` restores the same kind/data or deletes only the value when it was originally absent. This is the useful data behavior, independent of the old transaction framework.

Clean implementation requirements:
- use a new simple per-endpoint baseline record, not the legacy JSON schema;
- create it only on the first attach to that endpoint; never overwrite it on re-attach or application update;
- store it under the MicBridge application-owned state directory so updates preserve it and final uninstall can restore it before removing the application directory;
- do not create a ProgramData runtime/log/receipt directory;
- support multiple selected endpoints by keeping one baseline per endpoint GUID;
- baseline data must contain only the original endpoint values and the small set of facts needed to restore their original absence/presence. No hashes, signatures, receipt links, transaction IDs, journals or ownership claims.

### Global COM registration (application-level, not endpoint-level)

Source: `install.ps1` COM section and `MicBridge.ComRegistrationRollback.psm1`.

Registry roots:
- `HKLM\\SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}`
- `HKLM\\SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}`

CLSID registration shape:
- default value at CLSID key: REG_SZ `MicBridge APO`;
- `InprocServer32` default: REG_SZ absolute path to installed `MicBridgeAPO.dll`;
- `InprocServer32\\ThreadingModel`: REG_SZ `Both`.

AudioEngine APO metadata:
- `FriendlyName`, `Copyright`: REG_SZ `MicBridge APO`;
- `MajorVersion`, `MinInputConnections`, `MaxInputConnections`, `MinOutputConnections`, `MaxOutputConnections`, `NumAPOInterfaces`: REG_DWORD 1;
- `MinorVersion`: REG_DWORD 0;
- `Flags`: REG_DWORD 15;
- `MaxInstances`: REG_DWORD 0xFFFFFFFF;
- `APOInterface0`: REG_SZ interface IID above.

These registrations are shared application-level COM metadata. They are not written per endpoint. The clean app lifecycle should register them once for the application and remove them only on final application uninstall, after all endpoint baselines have been restored. Application file update must not rewrite endpoint bindings or their baselines.

Legacy COM export/restore helpers are entangled with receipt/journal/ownership validation and are not to be ported as modules. The clean implementation may implement only the minimal registration values above and the corresponding baseline-aware restoration, without importing the legacy rollback framework.

## Incomplete legacy paths (do not mistake plans for executors)

- Device Manager has endpoint inventory, selection, binding inspection and UI actions, but the current detach handler explicitly reports that the safe executor is not implemented.
- `MicBridge.EndpointDetachPlan.psm1` builds a read-only plan and deliberately reports no execution authorization.
- `MicBridge.EndpointDetachTransaction.psm1` prepares evidence/journal state, but its invoke function deliberately throws rather than changing Registry/ACL.
- Installer Attach exists in `install.ps1`, but it is coupled to the installer lifecycle and must be extracted into a selected-device operation.
- The generic Registry snapshot helpers are useful behavior references; their transaction/evidence wrappers are not.

## Clean implementation sequence

1. Reuse the current capture endpoint enumerator.
2. Add a narrow Registry adapter with read/write/delete operations that preserve RegistryValueKind and can be unit-tested through a fake backend.
3. Add a per-endpoint baseline store under the app-owned state directory.
4. Add a selected-endpoint binding manager implementing the attach/detach transformations above.
5. Add tests for absence/presence, exact value types, repeated attach, vendor CompositeFX preservation, vendor entries added after attach, and safe FxProperties empty-key cleanup.
6. Add application-level COM registration as a separate lifecycle concern; do not mix it into per-endpoint attach/remove.
7. Wire the UI actions only after the operations and tests exist.

No live Registry, ACL, device, or audio-service changes are performed by CI tests.
