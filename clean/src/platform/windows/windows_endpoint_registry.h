#pragma once

#ifndef _WIN32
#error "Windows endpoint Registry adapter is available only on Windows."
#endif

#include "device/endpoint_binding_manager.h"

namespace micbridge::platform::windows {

class WindowsEndpointRegistry final : public device::IEndpointRegistry {
public:
    bool FxKeyExists(const std::wstring& endpoint_id, bool* exists) override;
    bool CaptureKeySecurity(const std::wstring& endpoint_id, bool fx_key,
                            device::RegistryKeySecuritySnapshot* snapshot) override;
    bool ValidateSecurityDescriptor(
        const device::RegistryKeySecuritySnapshot& snapshot) override;
    bool RestoreKeySecurity(const std::wstring& endpoint_id, bool fx_key,
                            const device::RegistryKeySecuritySnapshot& snapshot) override;
    bool ReadValue(const std::wstring& endpoint_id,
                   const std::wstring& value_name,
                   std::optional<device::RegistryValue>* value) override;
    bool WriteValue(const std::wstring& endpoint_id,
                    const std::wstring& value_name,
                    const device::RegistryValue& value) override;
    bool DeleteValue(const std::wstring& endpoint_id,
                     const std::wstring& value_name) override;
    bool RemoveFxKeyIfEmpty(const std::wstring& endpoint_id) override;
};

} // namespace micbridge::platform::windows
