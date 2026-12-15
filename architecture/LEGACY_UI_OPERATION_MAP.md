# Legacy UI-to-operation map

Reviewed against the retained legacy sources on `rebuild/clean-architecture-20261215`:
- `MicBridgeAPO/MicBridgeAPO/MicBridgeDeviceManager.ps1`
- `MicBridgeAPO/MicBridgeAPO/install.ps1`
- `MicBridgeAPO/MicBridgeAPO/MicBridgeUI.ps1`
- `MicBridgeAPO/MicBridgeAPO/MicBridgeDeviceManager.bat`
- `MicBridgeAPO/MicBridgeAPO/MicBridgeUI.bat`

This is a behavior map, not a porting instruction. The legacy UI's receipt, publisher-trust, journal, ACL, ProgramData, and installer orchestration mechanisms are excluded from the clean implementation.

## 1. Device-selection tab

| UI element / event | Legacy handler | Actual behavior | Mutation? |
|---|---|---|---|
| Initial display / form shown | `Refresh-Devices` | Enumerates capture endpoints through `MicBridge.DeviceDiscovery.GetCaptureEndpoints()`; displays active endpoints; preserves remembered endpoint ID. | No |
| Refresh button | `$refresh.Add_Click` -> `Refresh-Devices` | Re-enumerates devices, updates cards and states, preserves selection, invalidates stale verification, and starts a new verification for a selected endpoint if it is active. | No |
| Device checkbox checked | `$check.Add_CheckedChanged` | Maintains a single selected endpoint ID; clears the previous UI selection only; invalidates previous verification and starts asynchronous endpoint verification. | No |
| Device checkbox unchecked | Same `CheckedChanged` handler | Checks whether MicBridge CLSID is present in the endpoint CompositeFX value. If present or unknown, it restores the checkbox and explicitly refuses removal because the legacy safe detach executor is not implemented. If absent, it only clears the selection. | No |
| Automatic deselection when another device is checked | Same handler | Unchecks the previous card under event suppression and records `SELECTION_ONLY`; it deliberately does not detach the previous endpoint. | No |
| Verification result | `EndpointVerification.TryTakeResult` polled by `$verificationTimer` | Confirms exactly one endpoint ID is found and its Core Audio state is active. It does not install APO or write Registry. | No |
| Apply button | `$apply.Add_Click` | Re-enumerates and validates the selected active endpoint, then launches `install.ps1` elevated with that exact EndpointId. The installer performs application/APO COM registration and endpoint binding. UI performs a post-install Registry read-back. | Yes, through installer |

### Device discovery and verification internals

- `DeviceDiscovery.GetCaptureEndpoints` uses Core Audio `IMMDeviceEnumerator.EnumAudioEndpoints(eCapture, stateMask)`, reads endpoint ID, state, and friendly name.
- The visible list uses active endpoints. Verification and pre-apply refresh use all device states so a disabled/missing endpoint is distinguished from an active one.
- `EndpointVerification.Begin` runs on a thread-pool worker and queues a result. The WinForms timer consumes it on the UI thread.
- Verification is identity/state confirmation only. It is not APO registration, APO loading, or endpoint binding.
- The Apply preflight repeats enumeration immediately before launching the installer, and the installer itself repeats active-state and endpoint-to-registry-identity checks before writing.

## 2. Actual legacy Attach operation

The Apply button is the only operational Attach path in this device page:
1. Requires exactly one selected endpoint and a fresh `Verified` result for that same endpoint.
2. Re-enumerates endpoints and confirms exactly one matching active endpoint.
3. Launches `install.ps1` elevated, passing the selected `EndpointId`.
4. The installer registers the APO COM class and AudioEngine APO metadata, then writes the endpoint FxAssociation and CompositeFX values while preserving existing third-party CompositeFX entries.
5. The UI re-reads the endpoint binding and COM/APO registration to decide whether to display the applied state.

The old Apply handler also contains publisher/signature confirmations and receipt/journal/ACL coordination. Those are legacy mechanisms and must not be copied into the clean architecture. The operational responsibilities above are the behavior to reimplement separately and deliberately.

## 3. Detach is not implemented in the legacy UI

This distinction is critical:
- Unchecking an attached endpoint does **not** remove APO.
- When the MicBridge CLSID is found in CompositeFX, the handler logs a refusal, restores the checkbox, and displays that safe detach is not implemented.
- Unchecking an endpoint where MicBridge is already absent only clears the UI selection.
- Switching selection to another endpoint is selection-only; it never detaches the previous endpoint.

Therefore the clean UI must not wire checkbox state directly to `Detach` without a distinct, explicit operation affordance and a real tested detach implementation. A UI selection change is not an uninstall/detach request.

## 4. Status tab

| UI element / event | Legacy handler | Actual behavior | Mutation? |
|---|---|---|---|
| Status refresh | `Refresh-Ui`, timer every 1 second | Reads the APO-published status file and control file; updates state, endpoint, TX/RX, format, freshness, underrun/drop and CPU display. | Read-only |
| Processing control button | `$btn.Add_Click` | Toggles `Enabled=0/1` in `control.ini`, then refreshes the display. This is a processing bypass/enable control, not endpoint Attach/Detach. | Writes control setting |
| AudioDG CPU estimate | `Update-AudioDgCpu` | Samples `audiodg` process CPU time for display. | Read-only |
| Endpoint inventory watcher | `$deviceWatchTimer`, every 2.5 seconds | Re-enumerates capture endpoints; on inventory change invokes the observational `Refresh-Devices` path. | Read-only |

### Status truth conditions

- The APO is the producer of live telemetry; the UI reads it.
- The UI checks the status timestamp freshness before presenting a live state.
- TX activity is considered recent only when the counter is nonzero and advances within the configured window.
- RX activity is considered recent only when the RX counter is nonzero and `rxAgeMs` is fresh.
- The full-path waveform is active only for `PROCESSING` with recent TX and RX.
- The connected badge is a separate APO/input/send-readiness signal and is not proof of completed TX+RX processing.
- The status page does not attach, detach, register COM, or choose a device.

## 5. Startup and compatibility entry points

- `MicBridgeUI.ps1` is a compatibility entry point that forwards to `MicBridgeDeviceManager.ps1`; it does not implement a second UI or operation path.
- Both batch launchers start their corresponding PowerShell entry point; the unified manager hosts both tabs.
- The form's timers are stopped on close.

## 6. Clean-architecture wiring contract

The new application should preserve the behavior boundaries, not the legacy implementation:

1. **Discovery service** — enumerate capture endpoints and return ID/name/state; read-only.
2. **Selection state** — one optional selected endpoint; selection and auto-deselection never mutate Windows.
3. **Verification service** — fresh Core Audio lookup for the exact selected ID and active state; read-only.
4. **Explicit Attach command** — separate user action; revalidate live endpoint immediately before registry writes; call the clean binding manager. Application-level COM/APO registration is a separate prerequisite/lifecycle service, not hidden inside selection.
5. **Explicit Detach command** — separate user action and separate confirmation/feedback; call the clean detach operation only after its baseline/ownership semantics are complete. Never overload checkbox uncheck.
6. **Processing control** — separate from Attach/Detach; update the app/APO runtime control mechanism only.
7. **Status view model** — read-only telemetry consumer; distinguish APO ready, input ready, TX, RX, and actual processing.
8. **Refresh/hot-plug watcher** — refresh discovery and verification only; never mutate bindings.

## 7. Current clean-code coverage and gaps

| Responsibility | Clean code currently present | Remaining work |
|---|---|---|
| Capture endpoint discovery | `capture_endpoint_enumerator.*` | Connect to the new UI/view model. |
| Live active-endpoint validation | `windows_endpoint_validator.*` | Inject into the runtime Attach composition root; the current smoke test exercises the validator, but this alone does not prove UI-to-manager wiring. |
| Endpoint Attach/Detach logic | `endpoint_binding_manager.*` | Wire only through explicit commands; verify baseline persistence and rollback behavior. |
| Windows Registry adapter | `windows_endpoint_registry.*` | Verify complete runtime construction and error propagation. |
| Endpoint baseline store | `endpoint_baseline_store.*` | Connect to the Attach/Detach lifecycle without importing receipts/journals. |
| COM/APO registration | Not yet implemented in clean code | Implement separately with exact registry value types and a simple app-owned baseline. |
| UI and selection state | No clean UI integration currently identified | Port UI events as commands/view-model transitions, not as Registry code in event handlers. |
| Processing enable/bypass control | No clean runtime-control adapter currently identified | Define the narrow runtime control contract; keep independent from endpoint binding. |
| Live status telemetry | No clean status consumer currently identified | Port the telemetry contract and truthful TX/RX/freshness semantics. |
| APO runtime / COM object | Not yet ported to clean target | Port and validate APO before claiming end-to-end operation. |

## 8. Explicit non-porting list

Do not port from the legacy UI or installer:
- Publisher prompts, certificate pinning, Authenticode gates, and signature ceremony.
- Receipts, provenance, transaction journals, recovery orchestration, or package-folder runtime.
- ACL/ownership manipulation and ProgramData baseline/receipt storage.
- The legacy fake Detach refusal as a substitute for a real Detach operation.
- UI code that directly writes Registry.

Preserve the user-visible operational separation: selecting a microphone is not attaching APO; attaching APO is not enabling/disabling processing; status refresh is observational; and removing APO is a distinct explicit device operation.
