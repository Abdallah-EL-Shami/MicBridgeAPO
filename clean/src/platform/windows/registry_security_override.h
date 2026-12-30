#pragma once

#ifndef _WIN32
#error "Registry security override is available only on Windows."
#endif

#include <windows.h>
#include <cstdint>
#include <string>
#include <vector>

namespace micbridge::platform::windows {

// Temporarily gives the local Administrators group ownership and the limited
// create-subkey/set-value rights on one existing registry key. Restore() puts
// back the captured descriptor; RestoreTo() applies a durable baseline descriptor.
class RegistrySecurityOverride final {
public:
    RegistrySecurityOverride(HKEY root, const std::wstring& subkey,
                             bool grant_inheritance = true) noexcept;
    ~RegistrySecurityOverride();

    RegistrySecurityOverride(const RegistrySecurityOverride&) = delete;
    RegistrySecurityOverride& operator=(const RegistrySecurityOverride&) = delete;

    bool active() const noexcept { return active_; }
    // True when a partial temporary ACL mutation still needs rollback.
    bool restore_pending() const noexcept {
        return mutation_started_ && !restored_ && key_ != nullptr;
    }
    bool has_target_handle() const noexcept {
        return key_ != nullptr;
    }
    // Borrowed handle: valid only while this override object remains alive.
    // Callers must not close it or retain it beyond the object's lifetime.
    HKEY target_handle() const noexcept { return key_; }
    bool mutation_started() const noexcept { return mutation_started_; }
    DWORD error() const noexcept { return error_; }
    DWORD failure_stage() const noexcept { return failure_stage_; }
    bool adjust_returned_true() const noexcept { return adjust_returned_true_; }
    DWORD adjust_last_error() const noexcept { return adjust_last_error_; }
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    using AdjustTokenPrivilegesFunction = BOOL (WINAPI *)(
        HANDLE, BOOL, PTOKEN_PRIVILEGES, DWORD, PTOKEN_PRIVILEGES, PDWORD);
    static void SetAdjustTokenPrivilegesForTesting(
        AdjustTokenPrivilegesFunction function) noexcept;
    static void SetRestoreFailureInjectionForTesting(
        bool fail_after_owner_mutation, bool fail_next_restore) noexcept;
#endif
    bool Restore() noexcept;
    // Applies a validated self-relative Owner/Group/DACL descriptor and marks
    // the temporary override complete so the destructor cannot undo it.
    bool RestoreTo(const std::vector<std::uint8_t>& descriptor) noexcept;
    static bool PreflightInheritance(HKEY root, const std::wstring& subkey,
                                     DWORD* error) noexcept;
    // Publishes the baseline DACL to descendants, then reapplies and verifies
    // the complete descriptor exactly. Fails closed if any descendant has an
    // absent/NULL DACL; use only for the endpoint parent, never FxProperties.
    bool RestoreToWithInheritance(
        const std::vector<std::uint8_t>& descriptor) noexcept;

private:
    bool EnableRequiredPrivileges() noexcept;
    bool OpenTargetKey() noexcept;
    bool RestorePrivileges() noexcept;
    bool CaptureOriginalDescriptor() noexcept;
    bool ApplyTemporaryOwnerAndDacl() noexcept;

    HKEY root_ = nullptr;
    std::wstring subkey_;
    HKEY key_ = nullptr;
    bool grant_inheritance_ = true;
    bool mutation_started_ = false;
    std::vector<std::uint8_t> original_descriptor_;
    HANDLE token_ = nullptr;
    TOKEN_PRIVILEGES previous_backup_{};
    TOKEN_PRIVILEGES previous_restore_{};
    bool backup_changed_ = false;
    bool restore_changed_ = false;
    bool active_ = false;
    bool restored_ = false;
    bool durable_restore_completed_ = false;
    DWORD error_ = ERROR_SUCCESS;
    DWORD failure_stage_ = 0;
    bool adjust_returned_true_ = false;
    DWORD adjust_last_error_ = ERROR_SUCCESS;
    DWORD privilege_restore_error_ = ERROR_SUCCESS;
    DWORD privilege_restore_failure_stage_ = 0;
};

} // namespace micbridge::platform::windows
