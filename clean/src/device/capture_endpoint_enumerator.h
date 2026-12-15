#pragma once

#ifndef _WIN32
#error "Capture endpoint enumeration is available only on Windows."
#endif

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <string>
#include <vector>

namespace micbridge::device {

struct CaptureEndpoint {
    std::wstring id;
    std::wstring friendly_name;
    DWORD state = 0;
};

// The caller must initialize COM on the calling thread before invoking this function.
// This function is read-only: it enumerates capture endpoints and does not change
// endpoint state, FxProperties, registry values, or device configuration.
HRESULT EnumerateCaptureEndpoints(
    DWORD state_mask,
    std::vector<CaptureEndpoint>* endpoints) noexcept;

} // namespace micbridge::device
