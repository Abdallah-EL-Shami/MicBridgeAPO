# Audio format contract

## Three different formats must not be conflated

1. **Hardware/device format** — the AT2040USB format shown by Windows Sound Control Panel. The user currently sees 24-bit PCM here.
2. **Audio Engine / APO connection format** — the format negotiated between the Windows Audio Engine and this APO. The APO accepts IEEE Float32 only.
3. **ReaStream transport format** — the bridge's UDP payload is Float32. It is independent of the USB device's advertised PCM format.

A 24-bit PCM device format does not, by itself, mean the APO receives 24-bit PCM buffers. In shared-mode audio, Windows can convert between standard PCM stream formats and the floating-point samples used internally by the audio engine. Microsoft's format-negotiation documentation describes the engine's proposed format for LFX; the actual format passed to this endpoint APO must still be confirmed from its own negotiation and LockForProcess diagnostics.

## Current format validation

The experiment accepts common uncompressed Windows input formats and converts them to an internal Float32 working buffer before any bridge processing:

- PCM unsigned 8-bit
- PCM signed 16-bit, packed 24-bit, and 32-bit (including WAVEFORMATEXTENSIBLE valid-bit layouts such as 24 valid bits in a 32-bit container)
- IEEE Float32 and Float64
- Plain WAVEFORMATEX and WAVEFORMATEXTENSIBLE encodings, with validated subtype, channel count, sample rate, block alignment, average byte rate, valid-bit count, and channel mask

The APO output connection remains IEEE Float32. Input and output must have matching sample rate and channel count; bit depth and encoding may differ. The APO no longer advertises APO_FLAG_INPLACE or bit-depth matching because it performs conversion into a preallocated scratch buffer. Unsupported compressed formats, unusual encodings, channel counts above 8, and rates outside 8–384 kHz are rejected explicitly.

This conversion is isolated from ReaStream. It does not alter the ReaStream packet header, payload representation, UDP port, IDs, channel handling, or receive resampling. ReaStream continues to send and receive Float32 payloads exactly as before.

## ReaStream payload contract and limits

- The current implementation parses a 47-byte header and a Float32 payload, with a receive payload ceiling of 4096 bytes.
- Both the Cantabile ReaStream receiver and MicBridge receive on UDP/58710. The bridge therefore uses SO_REUSEADDR and requires local-broadcast transmission so the datagram can be fanned out; set the Cantabile ReaStream Send IP to `127.255.255.255` to match MicBridge.ini. Windows does not guarantee deterministic delivery for competing unicast sockets on a shared port. The receive path accepts packets sourced from any local IPv4 interface, including loopback, and rejects remote senders.
- The Windows UDP shared-broadcast smoke test verifies fan-out only when both test sockets opt into SO_REUSEADDR; it does not establish which socket options the proprietary ReaStream build uses. The target probe must confirm both Cantabile and AudioDG own UDP/58710 while capture is active. Windows permits cross-account sharing only under specific socket-option conditions; Microsoft warns that SO_REUSEADDR can allow local port hijacking and shared-port delivery is not generally deterministic. The local-interface check is not process authentication, so treat this as a local-machine compatibility trade-off, not a security boundary.
- It accepts mono or stereo return packets only; stereo is downmixed by averaging the two channels.
- The implementation treats payloads as planar Float32. This remains an observed/inferred protocol assumption, not an official ReaStream specification. Validate it against the exact installed ReaStream version with captured mono and stereo packets before release.
- Receive-side sample-rate conversion now uses the same stateful LinearResampler implementation exercised by portable tests. A sample-rate change resets its phase/history.
- The APO output uses the tested Blender for a gradual dry/wet transition, underrun fallback, recovery, and queue-overrun control.
- The bridge reports its configured jitter-buffer target as APO latency. Actual end-to-end network latency can vary and is not fully represented by this target.

## EFX registration experiment

This branch registers MicBridge through PKEY_FX_EndpointEffectClsid (property ID 7, REG_SZ), the direct single endpoint-effect property. It preserves the existing PKEY_CompositeFX_EndpointEffectClsid (property ID 15, REG_MULTI_SZ) baseline for recovery and removes only a stale MicBridge CLSID from the live composite list, retaining vendor entries. The previous direct endpoint-effect value and the composite baseline are restored by the existing rollback/uninstall transaction.

This is an experiment, not proof that Windows will select the direct property on the target endpoint. Verify the actual registry state, Audio Engine activation callbacks, and vendor APO coexistence on Windows 10 before considering release.

## Optional auxiliary-input interface diagnostic

The interface GUID `{4CEB0AAB-FA19-48ED-A857-87771AE1B768}` identifies `IApoAuxiliaryInputConfiguration`. Microsoft documents it as an optional interface for adding/removing auxiliary input streams and negotiating those streams. Its minimum supported client is Windows 10 build 20348. The target machine is Windows 10 build 19045, and MicBridge is a single-input endpoint effect, not an AEC APO. Therefore `E_NOINTERFACE` for this IID is expected and does not invalidate successful queries for `IAudioProcessingObject`, `IAudioProcessingObjectRT`, `IAudioProcessingObjectConfiguration`, or `IAudioSystemEffects`. MicBridge deliberately does not implement the auxiliary-input/AEC API in this experiment. [Microsoft interface documentation](https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/nn-audioenginebaseapo-iapoauxiliaryinputconfiguration).

## Required verification before release

- Capture the APO's format-negotiation and LockForProcess logs on the target Windows 10 machine.
- Confirm the negotiated input/output formats and frame counts on the target Audio Engine.
- Capture actual ReaStream packets from the installed plugin version and verify header fields, planar/interleaved layout, mono/stereo, packet size, and rate changes.
- Verify that Windows builds the intended composite EFX chain and that Realtek processing is preserved in the expected order.
- Run `micbridge_udp_broadcast_share_smoke` on Windows and verify both ReaStream and MicBridge receive the same local-broadcast packet on UDP/58710.
- Test startup, sustained processing, underrun, recovery, and application close/reopen behavior.
