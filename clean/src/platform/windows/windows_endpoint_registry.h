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
    std::wstring* operation_id,
    HKEY* created_target_handle = nullptr);
LONG CreateOwnedFxKeyForWriteForOperation(
    HKEY hive, const std::wstring& target_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    bool baseline_fx_key_existed, const std::wstring& operation_id,
    HKEY* created_target_handle = nullptr);

class IRegistrySecurityOverride {
public:
    virtual ~IRegistrySecurityOverride() = default;
    virtual bool active() const noexcept = 0;
    virtual bool has_target_handle() const noexcept = 0;
    // Borrowed target handle. It must never be closed by the caller and is
    // valid only while the override object remains alive. A null default keeps
    // existing test doubles source-compatible until they model real handles.
    virtual HKEY target_handle() const noexcept { return nullptr; }
    virtual DWORD error() const noexcept = 0;
    virtual DWORD failure_stage() const noexcept = 0;
    virtual bool adjust_returned_true() const noexcept = 0;
    virtual DWORD adjust_last_error() const noexcept = 0;
    virtual bool RestoreTo(const std::vector<std::uint8_t>& descriptor) noexcept = 0;
    virtual bool RestoreToWithInheritance(
        const std::vector<std::uint8_t>& descriptor) noexcept = 0;
};

class WindowsEndpointRegistry final : public device::IEndpointRegistry {
public:
    ~WindowsEndpointRegistry() override;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    using OverrideFactoryForTesting = std::unique_ptr<IRegistrySecurityOverride> (*) (
        HKEY, const std::wstring&, bool);
    static void SetOverrideFactoryForTesting(OverrideFactoryForTesting factory) noexcept;
    using FxKeyExistsFunctionForTesting = bool (*)(const std::wstring&, bool*) noexcept;
    static void SetFxKeyExistsForTesting(
        FxKeyExistsFunctionForTesting function) noexcept;
    static void SetRegistryRootForTesting(HKEY root) noexcept;
    using BeforeOwnedFxValueWriteHookForTesting =
        void (*)(HKEY hive, const std::wstring& target_key_path);
    static void SetBeforeOwnedFxValueWriteHookForTesting(
        BeforeOwnedFxValueWriteHookForTesting hook) noexcept;
    using AfterRestoreSecurityHandleOpenHookForTesting =
        void (*)(HKEY hive, const std::wstring& target_key_path,
                 HKEY target_handle);
    static void SetAfterRestoreSecurityHandleOpenHookForTesting(
        AfterRestoreSecurityHandleOpenHookForTesting hook) noexcept;
    using BeforeTemporaryValueWriteHookForTesting = bool (*)(size_t value_index);
    static void SetBeforeTemporaryValueWriteHookForTesting(
        BeforeTemporaryValueWriteHookForTesting hook) noexcept;
#endif
    bool PrepareAttachSecurity(const std::wstring& endpoint_id, const device::EndpointBaseline& baseline) override;
    bool PrepareAttachSecurity(const std::wstring& endpoint_id,
                               const device::EndpointBaseline& baseline,
                               const device::EndpointOperationIntent& intent) override;
    bool AttachSecurityRestorePending() const noexcept override;
    bool RestoreAttachSecurity(const std::wstring& endpoint_id, const device::EndpointBaseline& baseline) override;
    bool FxKeyExists(const std::wstring& endpoint_id, bool* exists) override;
    bool CaptureFxRegistryTree(const std::wstring& endpoint_id, device::EndpointRegistryTreeSnapshot* snapshot) override;
    bool CreateBaselineTemporaryKey(
        const std::wstring& endpoint_id,
        const device::EndpointBaseline& baseline,
        const device::EndpointOperationIntent& intent) override;
    bool CreateBaselineTemporaryKey(
        const std::wstring& endpoint_id,
        const device::EndpointBaselineRestoreImage& image,
        const device::EndpointOperationIntent& intent) override;
    bool OpenValidatedBaselineTemporaryKey(
        const std::wstring& endpoint_id,
        const device::EndpointBaseline& baseline,
        const device::EndpointOperationIntent& intent,
        std::unique_ptr<device::IEndpointTemporaryKeyLease>* lease) override;
    bool OpenValidatedBaselineTemporaryKey(
        const std::wstring& endpoint_id,
        const device::EndpointBaselineRestoreImage& image,
        const device::EndpointOperationIntent& intent,
        std::unique_ptr<device::IEndpointTemporaryKeyLease>* lease) override;
    bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring& endpoint_id,
        const device::EndpointBaseline& baseline,
        const device::EndpointOperationIntent& intent) override;
    bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring& endpoint_id,
        const device::EndpointBaselineRestoreImage& image,
        const device::EndpointOperationIntent& intent) override;
    bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring& endpoint_id,
        const device::EndpointBaseline& baseline,
        bool* removed) override;
    bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring& endpoint_id,
        const device::EndpointBaselineRestoreImage& image,
        bool* removed) override;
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
    std::unique_ptr<IRegistrySecurityOverride> attach_parent_override_;
    std::unique_ptr<IRegistrySecurityOverride> attach_fx_override_;
    bool attach_fx_originally_existed_ = false;
    bool attach_fx_restore_required_ = false;
    bool attach_parent_restored_ = false;
    bool attach_operation_context_active_ = false;
    std::wstring attach_operation_id_;
};

} // namespace micbridge::platform::windows
