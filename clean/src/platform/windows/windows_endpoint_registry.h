#pragma once

#ifndef _WIN32
#error "Windows endpoint Registry adapter is available only on Windows."
#endif

#include "device/endpoint_binding_manager.h"
#include "platform/windows/registry_security_override.h"
#include <memory>

namespace micbridge::platform::windows {

// A key that existed in the immutable baseline must never be recreated as
// MicBridge-owned if it disappears during the same Attach operation.
constexpr bool MayCreateOwnedFxKeyForAttach(bool baseline_fx_key_existed) noexcept {
    return !baseline_fx_key_existed;
}

// Creates a missing FxProperties key only when the immutable baseline says it
// did not exist. Returns ERROR_ACCESS_DENIED rather than claiming a recreated
// key when the baseline originally contained it.
LONG CreateOwnedFxKeyForWrite(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    bool baseline_fx_key_existed,
    std::wstring* operation_id);

// An existing FxProperties key always requires restoration of its immutable
// descriptor once an override attempt is made, even if construction fails.
constexpr bool RequiresFxDescriptorRestoreForAttach(
    bool baseline_fx_key_existed, bool override_attempted) noexcept {
    return baseline_fx_key_existed && override_attempted;
}

// A required descriptor restore is complete only when an override object
// exists and its descriptor restoration and verification both succeeded.
constexpr bool FxDescriptorRestoreSucceeded(
    bool restore_required, bool override_present,
    bool descriptor_restored) noexcept {
    return !restore_required || (override_present && descriptor_restored);
}

LONG CreateOwnedFxKeyForWrite(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    bool baseline_fx_key_existed,
    std::wstring* operation_id);

class WindowsEndpointRegistry final : public device::IEndpointRegistry {
public:
    ~WindowsEndpointRegistry() override;
    bool PrepareAttachSecurity(const std::wstring& endpoint_id, const device::EndpointBaseline& baseline) override;
    bool AttachSecurityRestorePending() const noexcept override;
    bool RestoreAttachSecurity(const std::wstring& endpoint_id, const device::EndpointBaseline& baseline) override;
    bool FxKeyExists(const std::wstring& endpoint_id, bool* exists) override;
    bool CaptureFxValues(const std::wstring& endpoint_id, std::vector<device::NamedRegistryValue>* values) override;
    bool CaptureKeySecurity(const std::wstring& endpoint_id, bool fx_key,
                            device::RegistryKeySecuritySnapshot* snapshot) override;
    bool ValidateSecurityDescriptor(
        const device::RegistryKeySecuritySnapshot& snapshot) override;
    bool PreflightParentSecurityRestore(
        const std::wstring& endpoint_id,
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

private:
    std::unique_ptr<RegistrySecurityOverride> attach_parent_override_;
    std::unique_ptr<RegistrySecurityOverride> attach_fx_override_;
    bool attach_fx_originally_existed_ = false;
    bool attach_fx_restore_required_ = false;
    bool attach_parent_restored_ = false;
};

} // namespace micbridge::platform::windows
