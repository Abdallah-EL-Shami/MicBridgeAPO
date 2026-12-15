# APO Core Extraction Review

## Ported in this branch

- `clean/src/apo/mb_core.h`: platform-independent ReaStream packet model, packet validation/packing, planar-to-mono extraction, bounded SPSC sample ring, linear resampler, and wet/dry blender.
- `clean/tests/core_tests.cpp`: the existing golden-capture, malformed-packet, channel mapping, ring, chunking, resampler continuity, and blender regression suite, with its include redirected to the clean source tree.
- `clean/CMakeLists.txt`: the clean test target now includes `clean/src` and compiles the extracted regression suite.

The implementation was copied as a cohesive unit rather than rewritten, preserving known protocol behavior while moving it out of the legacy tree.

## CI verification

- Clean architecture build #2 passed after adding the DSP header.
- Clean architecture build #3 passed after wiring and compiling the legacy regression suite against the clean header.
- These runs validate portable core compilation/tests only. They do not build or load the Windows APO DLL.

## Important issues found during source review

1. Legacy APO source defines a second private `ReaHdr` layout even though `mb_core.h` already defines the protocol header. The clean APO must use one canonical protocol definition to prevent layout drift.
2. Legacy APO's `DataPath` hardcodes `%ProgramData%\\MicBridgeAPO` for config, control state, status, and log files. None of these path helpers should be ported as-is.
3. Legacy APO's `Log` performs synchronous directory creation, file rotation, and file writes. It is called from many COM/control methods; the real-time `APOProcess` callback intentionally avoids file I/O. The clean diagnostics layer should retain that separation and use a bounded non-blocking event handoff from audio/control code to a worker.
4. Legacy `StartBridge` loads configuration and control state from ProgramData and starts Winsock/network workers. The new APO should retain the necessary transport behavior but use a documented app-owned configuration contract and deterministic worker lifecycle, not the old ProgramData layout.
5. Legacy `RunStartupDiagnostics` reads registry state for diagnostics. It should be kept read-only and reduced to useful operational facts; it must not become an implicit installer or mutate endpoint state.
6. `audio_sample_converter.h` is a Windows-format adapter because it depends on `WAVEFORMATEX` and Windows GUID comparison. Keep it separate from the portable DSP core under the Windows APO adapter and add dedicated Windows format tests.
7. The legacy device manager explicitly labels itself a read-only discovery prototype. It contains endpoint enumeration and UI styling, but this is not proof of implemented Attach/Remove behavior. The clean device mutation API must be designed and tested independently.

## Next extraction boundary

Before moving the large APO COM implementation, split it into these responsibilities:

- COM/APO lifecycle and registration exports.
- Audio format negotiation and conversion.
- ReaStream socket lifecycle and send/receive worker threads.
- Real-time sample conversion/mixing.
- Diagnostics and runtime status.
- Configuration loading.

Do not move the entire legacy translation unit wholesale. It mixes all of the above with ProgramData paths, legacy initialization gates, diagnostics, and old runtime assumptions.
