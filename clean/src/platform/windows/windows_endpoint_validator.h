#pragma once

#ifndef _WIN32
#error "Windows endpoint validation is available only on Windows."
#endif

#include "device/endpoint_binding_manager.h"

namespace micbridge::platform::windows {

// Re-queries Core Audio on every call. The caller must initialize COM on
// the calling thread. No cached enumeration result is trusted for Attach.
class WindowsEndpointValidator final : public device::IEndpointValidator {
public:
    bool IsActiveCaptureEndpoint(const std::wstring& endpoint_id) override;
};

} // namespace micbridge::platform::windows
