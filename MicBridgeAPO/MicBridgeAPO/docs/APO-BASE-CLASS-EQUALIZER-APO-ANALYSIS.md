# APO Base-Class Integration and Equalizer APO Research

## Current branch baseline

- Branch: `research/build-2012-format-negotiation`
- Verified successful workflows: Build 2078 and Build 2079.
- This document is a design/research record only. It does not claim that a new base class has been integrated or that APO activation/processing has been confirmed on a target machine.

## Current MicBridge implementation (source inspection)

`src/MicBridgeAPO.cpp` currently implements the APO interfaces directly:

- `MicBridgeAPO : IAudioProcessingObject, IAudioProcessingObjectRT, IAudioProcessingObjectConfiguration, IAudioSystemEffects2`
- It does **not** currently inherit from `CBaseAudioProcessingObject`.
- The requested lifecycle methods already exist as direct overrides:
  - `Initialize`
  - `IsInputFormatSupported`
  - `LockForProcess`
  - `UnlockForProcess`
  - `APOProcess`

### Existing behavior worth preserving

1. **Initialize**
   - Validates null/size combinations and repeated initialization.
   - Validates `APOInitBaseStruct` and the MicBridge CLSID.
   - Recognizes only exact known system-effects V1/V2 payload sizes before interpreting their device-collection members.
   - Retrieves endpoint identity from the initialization context rather than enumerating/selecting endpoints inside the APO.
   - Keeps unknown payloads fail-closed for bridge activation.

2. **IsInputFormatSupported**
   - Uses MicBridge's explicit audio-format parser and requires a compatible input/output layout for its current in-place design.
   - The current format parser supports PCM/IEEE-float cases beyond a Float32-only assumption. Preserve this when evaluating any base-class defaults; the project must continue validating the user's 16-bit/24-bit and 44.1/48/96-kHz cases where the APO contract presents those formats.

3. **LockForProcess**
   - Requires one input and one output connection.
   - Validates connection pointers, state, format, rate/channel agreement, channel bounds and frame limits.
   - Allocates Float32 scratch buffers before the real-time callback.
   - Starts the bridge only when the recognized initialization context permits it.

4. **UnlockForProcess**
   - Stops the bridge, releases scratch capacity, reports processing counters and clears the locked state.

5. **APOProcess**
   - Handles `BUFFER_VALID`, `BUFFER_SILENT`, and `BUFFER_INVALID` distinctly.
   - Decodes into preallocated Float32 scratch, processes the bridge path, encodes output and updates connection properties.
   - Must remain nonblocking and allocation-free on the real-time thread. Any future DSP/equalizer work must preserve that rule.

## What CBaseAudioProcessingObject means

Microsoft documents `CBaseAudioProcessingObject` as a helper base class declared in `BaseAudioProcessingObject.h`. It supplies common implementations for much of `IAudioProcessingObject`, `IAudioProcessingObjectRT`, and `IAudioProcessingObjectConfiguration`; the DSP-specific `APOProcess` remains the derived class's responsibility. The class is not itself a replacement for COM activation, APO registration, or endpoint effect placement.

The base class exposes overridable hooks including `ValidateAndCacheConnectionInfo` and `ValidateDefaultAPOFormat`. The default format policy is centered on the standard Float32 APO path. MicBridge's current format policy and custom initialization payload are specialized, so adopting the base class must not silently replace the existing validation rules or narrow supported formats.

## Equalizer APO architectural observations

The publicly visible Equalizer APO source is GPL-licensed. This project uses it only as an architectural reference; do not copy its implementation or transplant GPL code into MicBridge.

The inspected Equalizer APO class:

- Inherits from `CBaseAudioProcessingObject`.
- Performs device/context and optional child-APO setup during `Initialize`.
- Delegates format negotiation to a child APO when present, otherwise falls back to `CBaseAudioProcessingObject::IsInputFormatSupported`, then applies its own channel-layout policy.
- During `LockForProcess`, reads both uncompressed formats and frame limits, locks a child APO when present, calls the base lock, and initializes its filter engine using sample rate, channel counts, channel mask and maximum frame count.
- During `UnlockForProcess`, unlocks the child and then the base class.
- In `APOProcess`, handles valid/silent buffers, invokes a child APO if present, then runs its filter engine. It preserves the distinction between silent and valid output buffers.

These are useful lifecycle and DSP-initialization patterns, not code to copy. The inspected source is a mirror and may not represent every current Equalizer APO release or Windows-specific behavior.

## Safe integration sequence

1. Resolve the exact supported `CBaseAudioProcessingObject` implementation/header/library contract for the project's Windows SDK/WDK toolchain. Do not assume that a declaration header alone supplies the linkable implementation.
2. Add a compile-time probe target that constructs a minimal derived APO and verifies the exact SDK signatures and link dependencies without changing the production COM class.
3. Add tests for base-class initialization/lock state, supported format policy, channel masks, frame bounds, and failure unwinding.
4. Integrate the base class behind the existing COM factory while preserving aggregation identity, `IAudioSystemEffects2`, current CLSID/registration flags, endpoint-context handling, and all current format tests.
5. Keep MicBridge's custom `IsInputFormatSupported`, `LockForProcess`, and `UnlockForProcess` overrides where required. Call base implementations only after MicBridge-specific validation and only where their invariants match.
6. Keep `APOProcess` real-time safe: no heap allocation, locks, file/registry access, logging I/O, waits, or network I/O in the callback. Background bridge work must communicate through bounded lock-free buffers.
7. Extend the COM smoke test to exercise the complete lifecycle and real buffer semantics, then verify the workflow artifact. A successful CI build is not proof of activation in the user's Windows audio graph.

## Reference links

- Microsoft, Implementing Audio Processing Objects: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects
- Microsoft, Audio Processing Object Architecture: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/audio-processing-object-architecture
- Microsoft, APOProcess real-time contract: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/nf-audioenginebaseapo-iaudioprocessingobjectrt-apoprocess
- Microsoft SYSVAD Swap APO sample: https://github.com/microsoft/Windows-driver-samples/tree/main/audio/sysvad/APO/SwapAPO
- Equalizer APO source reference (GPL; architecture study only): https://github.com/mirror/equalizerapo/blob/master/EqualizerAPO/EqualizerAPO.cpp


## New dependency evidence and non-invasive link probe

A review of Microsoft's public Windows-driver-samples now identifies the concrete implementation library used by its SYSVAD APO projects: `AudioBaseProcessingObjectV140.lib`. The official sample project files also list `audiomediatypecrt.lib` and `AudioEng.lib` alongside it. This is stronger evidence than the SDK header declaration alone.

References:
- [Microsoft SYSVAD SwapAPO project](https://github.com/microsoft/Windows-driver-samples/blob/main/audio/sysvad/APO/SwapAPO/SwapAPO.vcxproj) — links `AudioBaseProcessingObjectV140.lib`, `audiomediatypecrt.lib`, and `AudioEng.lib`.
- [Microsoft SYSVAD SwapAPO class](https://github.com/microsoft/Windows-driver-samples/blob/main/audio/sysvad/APO/SwapAPO/SwapAPO.h) — derives from `CBaseAudioProcessingObject`.
- [Microsoft SYSVAD SwapAPO implementation](https://github.com/microsoft/Windows-driver-samples/blob/main/audio/sysvad/APO/SwapAPO/swapapomfx.cpp) — explicitly invokes the base `LockForProcess`.

A separate CMake target, `micbridge_cbase_link_probe`, has been added. When the Windows kit/WDK installation exposes the base header and all three libraries, it compiles and links a minimal derived class whose constructor and destructor force resolution of the base implementation. It does not alter the production APO class. If the WDK files are absent, CMake reports that the probe was skipped; this is not counted as proof of availability.

**Current production decision:** `MicBridgeAPO` still does not inherit from `CBaseAudioProcessingObject`. Do not perform that refactor until the probe is observed passing in the actual build environment and the base class's default format/connection validation is reconciled with MicBridge's PCM 16/24-bit, float, channel-mask, sample-rate, aggregation, and `IAudioSystemEffects2` requirements. The probe is a dependency check, not an activation test.


## Production integration completed and verified

The dependency probe passed in Windows CI, so the production class was then migrated on the research branch:

- `MicBridgeAPO` now derives from `CBaseAudioProcessingObject` and `IAudioSystemEffects2`; it no longer directly lists the three APO base interfaces.
- The constructor supplies the existing static `RegProps()` to the base class.
- The existing custom `Initialize` validation remains authoritative and sets the base's protected `m_bIsInitialized` state only after successful validation. This follows the pattern used by Microsoft's SYSVAD APO samples that provide their own initialization logic.
- `LockForProcess` retains MicBridge's strict 1-in/1-out, matching-layout and frame-bound checks, then calls `CBaseAudioProcessingObject::LockForProcess`. If later scratch allocation fails, the base lock is unwound immediately.
- `UnlockForProcess` stops the bridge and releases MicBridge scratch state, then calls the base unlock method.
- `ValidateDefaultAPOFormat` overrides the base's default Float32-only policy. It admits PCM 16/24/32-bit containers (including 24-valid-bits-in-32-bit containers) and IEEE Float32, validates 1–8 channels, channel-mask population, and MicBridge's supported sample-rate range. The custom media-format negotiation remains in place.
- The production DLL now links the verified WDK libraries. CMake fails clearly if the required WDK header or libraries are missing; it no longer silently skips this dependency.
- The COM smoke test now supplies the required `APO_CONNECTION_DESCRIPTOR_SIGNATURE` and complete uncompressed format metadata, so the base class receives realistic connection descriptors.

**Verification:** GitHub Actions build 2099 completed successfully on commit `1e4c0a0f64e56ec60cf5881066c98910f1e11427`. The CBase constructor/destructor link probe, APO COM smoke test (including PCM16/PCM24 44.1/48/96 kHz lifecycle coverage), and APO real-time static contract test passed; the complete workflow concluded `success`.

This verifies compile/link and the tested APO lifecycle contracts. It does **not** prove that Windows has inserted the APO into a real capture endpoint graph on the user's machine. That still requires target-machine activation evidence and audio-engine logs.
