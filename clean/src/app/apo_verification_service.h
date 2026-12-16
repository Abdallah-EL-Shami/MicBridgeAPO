#pragma once

#include "app/apo_command_service.h"
#include "device/endpoint_binding_manager.h"

#include <string>

namespace micbridge::app {

enum class ApoVerificationStatus {
    Verified,
    NotApplied,
    Inconsistent
};

struct ApoVerificationResult {
    ApoVerificationStatus status = ApoVerificationStatus::Inconsistent;
    const wchar_t* detail = L"Uninitialized";
};

// Read-only verification. The caller supplies the expected DLL path and
// whether that file exists; this service never writes Registry or COM state.
class ApoVerificationService final {
public:
    ApoVerificationService(device::IEndpointRegistry& registry,
                           device::IEndpointValidator& validator,
                           IApoRegistration& registration) noexcept;

    ApoVerificationResult Verify(const std::wstring& endpoint_id,
                                 const std::wstring& expected_dll_path,
                                 bool expected_dll_exists);

private:
    device::IEndpointRegistry& registry_;
    device::IEndpointValidator& validator_;
    IApoRegistration& registration_;
};

} // namespace micbridge::app
