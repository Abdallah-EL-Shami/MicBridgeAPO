#include "app/apo_verification_service.h"

namespace micbridge::app {

ApoVerificationService::ApoVerificationService(
    device::IEndpointRegistry& registry,
    device::IEndpointValidator& validator,
    IApoRegistration& registration) noexcept
    : registry_(registry), validator_(validator), registration_(registration) {}

ApoVerificationResult ApoVerificationService::Verify(
    const std::wstring& endpoint_id,
    const std::wstring& expected_dll_path,
    bool expected_dll_exists) {
    if (endpoint_id.empty() || expected_dll_path.empty())
        return {ApoVerificationStatus::Inconsistent, L"InvalidArgument"};

    if (!validator_.IsActiveCaptureEndpoint(endpoint_id))
        return {ApoVerificationStatus::Inconsistent, L"EndpointInactiveOrUnreadable"};

    std::optional<device::RegistryValue> composite;
    if (!registry_.ReadValue(endpoint_id, device::kCompositeFxValue, &composite))
        return {ApoVerificationStatus::Inconsistent, L"CompositeFxReadFailed"};

    unsigned int binding_count = 0;
    if (composite) {
        if (composite->kind != device::RegistryValueKind::MultiString)
            return {ApoVerificationStatus::Inconsistent, L"CompositeFxTypeMismatch"};
        for (const auto& item : composite->multi_string_value) {
            if (item.size() == std::wstring(device::kMicBridgeClsid).size()) {
                bool equal = true;
                for (size_t i = 0; i < item.size(); ++i) {
                    wchar_t a = item[i], b = device::kMicBridgeClsid[i];
                    if (a >= L'a' && a <= L'z') a -= (L'a' - L'A');
                    if (b >= L'a' && b <= L'z') b -= (L'a' - L'A');
                    if (a != b) { equal = false; break; }
                }
                if (equal) ++binding_count;
            }
        }
    }

    if (binding_count == 0)
        return {ApoVerificationStatus::NotApplied, L"EndpointBindingAbsent"};
    if (binding_count != 1)
        return {ApoVerificationStatus::Inconsistent, L"DuplicateEndpointBinding"};

    if (!expected_dll_exists)
        return {ApoVerificationStatus::Inconsistent, L"ExpectedDllMissing"};

    bool registered = false;
    const RegistrationOperationResult registration_result =
        registration_.IsRegisteredFor(expected_dll_path, &registered);
    if (registration_result != RegistrationOperationResult::Success || !registered)
        return {ApoVerificationStatus::Inconsistent, L"ComOrApoMetadataMismatch"};

    return {ApoVerificationStatus::Verified, L"EndpointComApoAndDllMatch"};
}

} // namespace micbridge::app
