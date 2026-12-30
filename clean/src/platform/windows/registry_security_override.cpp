#include "platform/windows/registry_security_override.h"
#include "diagnostics/diagnostic_log.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <aclapi.h>
#include <sddl.h>

#include <algorithm>
#include <array>
#include <limits>

namespace micbridge::platform::windows {
namespace {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
RegistrySecurityOverride::AdjustTokenPrivilegesFunction g_adjust_token_privileges_for_testing = nullptr;
bool g_fail_after_owner_mutation_for_testing = false;
bool g_fail_next_restore_for_testing = false;
#endif

BOOL AdjustTokenPrivilegesCall(HANDLE token, BOOL disable_all,
                               PTOKEN_PRIVILEGES new_state, DWORD buffer_length,
                               PTOKEN_PRIVILEGES previous_state,
                               PDWORD return_length) noexcept {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (g_adjust_token_privileges_for_testing)
        return g_adjust_token_privileges_for_testing(
            token, disable_all, new_state, buffer_length,
            previous_state, return_length);
#endif
    return ::AdjustTokenPrivileges(token, disable_all, new_state,
        buffer_length, previous_state, return_length);
}

constexpr DWORD kMaximumSecurityDescriptorBytes = 64 * 1024;
constexpr SECURITY_INFORMATION kOwnerGroupDacl =
    OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
    DACL_SECURITY_INFORMATION;

bool ToComparableSddl(const std::vector<std::uint8_t>& descriptor,
                       std::wstring* sddl) noexcept {
    if (!sddl || descriptor.empty()) return false;
    LPWSTR text = nullptr;
    if (!ConvertSecurityDescriptorToStringSecurityDescriptorW(
            reinterpret_cast<PSECURITY_DESCRIPTOR>(
                const_cast<std::uint8_t*>(descriptor.data())),
            SDDL_REVISION_1, kOwnerGroupDacl, &text, nullptr))
        return false;
    *sddl = text;
    LocalFree(text);
    // Windows may materialize the inherited-DACL control marker. Match the
    // legacy rollback contract by ignoring that marker, not any ACE content.
    size_t position = 0;
    // A protected DACL with inherited ACEs is rendered as D:PAI(...).
    // Normalize only the inherited-control marker while preserving P, which
    // is semantically significant and must still match the immutable baseline.
    position = 0;
    while ((position = sddl->find(L"D:PAI(", position)) != std::wstring::npos) {
        sddl->replace(position, 6, L"D:P(");
        position += 4;
    }
    position = 0;
    while ((position = sddl->find(L"D:AI(", position)) != std::wstring::npos) {
        sddl->replace(position, 5, L"D:(");
        position += 3;
    }
    return true;
}

bool EquivalentSecurityDescriptors(
    const std::vector<std::uint8_t>& expected,
    const std::vector<std::uint8_t>& actual) noexcept {
    std::wstring expected_sddl, actual_sddl;
    return ToComparableSddl(expected, &expected_sddl) &&
           ToComparableSddl(actual, &actual_sddl) &&
           expected_sddl == actual_sddl;
}

bool IsUsableDaclDescriptor(
    const std::vector<std::uint8_t>& descriptor) noexcept {
    if (descriptor.empty() ||
        !IsValidSecurityDescriptor(
            const_cast<std::uint8_t*>(descriptor.data())))
        return false;
    BOOL present = FALSE;
    BOOL defaulted = FALSE;
    PACL dacl = nullptr;
    return GetSecurityDescriptorDacl(
               reinterpret_cast<PSECURITY_DESCRIPTOR>(
                   const_cast<std::uint8_t*>(descriptor.data())),
               &present, &dacl, &defaulted) != FALSE &&
           present && dacl && IsValidAcl(dacl);
}

bool ReadUsableDacl(HKEY key, DWORD* error) noexcept {
    if (!key || !error) return false;
    DWORD bytes = 0;
    LONG status = RegGetKeySecurity(
        key, DACL_SECURITY_INFORMATION, nullptr, &bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || bytes == 0 ||
        bytes > kMaximumSecurityDescriptorBytes) {
        *error = status == ERROR_SUCCESS ? ERROR_INVALID_DATA
                                         : static_cast<DWORD>(status);
        return false;
    }
    std::vector<std::uint8_t> descriptor(bytes);
    status = RegGetKeySecurity(
        key, DACL_SECURITY_INFORMATION,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor.data()), &bytes);
    if (status != ERROR_SUCCESS) {
        *error = static_cast<DWORD>(status);
        return false;
    }
    descriptor.resize(bytes);
    if (!IsUsableDaclDescriptor(descriptor)) {
        *error = ERROR_INVALID_SECURITY_DESCR;
        return false;
    }
    return true;
}

// SetSecurityInfo propagates inheritable ACE changes to every unprotected
// descendant. Inspect the complete existing subtree before granting or
// removing an inheritable ACE; absent/NULL DACLs are fail-closed.
bool PreflightDescendantDaclsFromKey(HKEY first, DWORD* error) noexcept {
    if (!first || !error) return false;
    struct PendingKey { HKEY key; unsigned depth; };
    std::vector<PendingKey> pending;
    try {
        pending.push_back({first, 0});
    } catch (...) {
        *error = ERROR_NOT_ENOUGH_MEMORY;
        return false;
    }
    size_t visited = 0;
    auto close_pending = [&]() {
        for (const auto& item : pending)
            if (item.key != first) RegCloseKey(item.key);
        pending.clear();
    };

    while (!pending.empty()) {
        const PendingKey current = pending.back();
        pending.pop_back();
        if (++visited > 16384 || current.depth >= 256) {
            if (current.key != first) RegCloseKey(current.key);
            close_pending();
            *error = ERROR_TOO_MANY_NAMES;
            return false;
        }

        DWORD subkey_count = 0;
        LONG status = RegQueryInfoKeyW(
            current.key, nullptr, nullptr, nullptr, &subkey_count,
            nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr);
        if (status != ERROR_SUCCESS) {
            if (current.key != first) RegCloseKey(current.key);
            close_pending();
            *error = static_cast<DWORD>(status);
            return false;
        }

        for (DWORD index = 0; index < subkey_count; ++index) {
            std::array<wchar_t, 256> name{};
            DWORD name_length = static_cast<DWORD>(name.size());
            status = RegEnumKeyExW(current.key, index, name.data(),
                &name_length, nullptr, nullptr, nullptr, nullptr);
            if (status != ERROR_SUCCESS) {
                if (current.key != first) RegCloseKey(current.key);
                close_pending();
                *error = static_cast<DWORD>(status);
                return false;
            }

            HKEY child = nullptr;
            status = RegOpenKeyExW(
                current.key, name.data(), 0,
                READ_CONTROL | KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, &child);
            if (status != ERROR_SUCCESS) {
                if (current.key != first) RegCloseKey(current.key);
                close_pending();
                *error = static_cast<DWORD>(status);
                return false;
            }
            if (!ReadUsableDacl(child, error)) {
                RegCloseKey(child);
                if (current.key != first) RegCloseKey(current.key);
                close_pending();
                return false;
            }
            try {
                pending.push_back({child, current.depth + 1});
            } catch (...) {
                RegCloseKey(child);
                if (current.key != first) RegCloseKey(current.key);
                close_pending();
                *error = ERROR_NOT_ENOUGH_MEMORY;
                return false;
            }
        }
        if (current.key != first) RegCloseKey(current.key);
    }
    *error = ERROR_SUCCESS;
    return true;
}

bool PreflightDescendantDacls(HKEY root, const std::wstring& subkey,
                              DWORD* error) noexcept {
    if (!root || subkey.empty() || !error) return false;
    HKEY first = nullptr;
    const LONG status = RegOpenKeyExW(root, subkey.c_str(), 0,
        READ_CONTROL | KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, &first);
    if (status != ERROR_SUCCESS) {
        *error = static_cast<DWORD>(status);
        return false;
    }
    const bool result = PreflightDescendantDaclsFromKey(first, error);
    RegCloseKey(first);
    return result;
}

bool EnablePrivilege(HANDLE token, const wchar_t* name,
                     TOKEN_PRIVILEGES* previous, bool* changed,
                     DWORD* error, DWORD* failure_stage,
                     bool* adjust_returned_true,
                     DWORD* adjust_last_error) noexcept {
    if (!previous || !changed || !error || !failure_stage) return false;
    LUID luid{};
    *failure_stage = 111;
    if (!LookupPrivilegeValueW(nullptr, name, &luid)) {
        *error = GetLastError();
        return false;
    }
    TOKEN_PRIVILEGES requested{};
    requested.PrivilegeCount = 1;
    requested.Privileges[0].Luid = luid;
    requested.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    DWORD previous_length = 0;
    SetLastError(ERROR_SUCCESS);
    *failure_stage = 112;
    const BOOL adjust_result = AdjustTokenPrivilegesCall(
        token, FALSE, &requested, sizeof(*previous), previous, &previous_length);
    const DWORD adjust_status = GetLastError();
    if (adjust_returned_true) *adjust_returned_true = adjust_result != FALSE;
    if (adjust_last_error) *adjust_last_error = adjust_status;
    if (adjust_result == FALSE) {
        *error = adjust_status;
        return false;
    }
    if (adjust_status != ERROR_SUCCESS) {
        *error = adjust_status;
        return false;
    }
    *changed = true;
    constexpr DWORD minimum_previous_bytes =
        sizeof(DWORD) + sizeof(LUID_AND_ATTRIBUTES);
    if (previous_length < minimum_previous_bytes ||
        previous_length > sizeof(*previous)) {
        *error = ERROR_INVALID_DATA;
        return false;
    }
    return true;
}
}

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
void RegistrySecurityOverride::SetAdjustTokenPrivilegesForTesting(
    AdjustTokenPrivilegesFunction function) noexcept {
    g_adjust_token_privileges_for_testing = function;
}

void RegistrySecurityOverride::SetRestoreFailureInjectionForTesting(
    bool fail_after_owner_mutation, bool fail_next_restore) noexcept {
    g_fail_after_owner_mutation_for_testing = fail_after_owner_mutation;
    g_fail_next_restore_for_testing = fail_next_restore;
}
#endif

bool RegistrySecurityOverride::PreflightInheritance(
    HKEY root, const std::wstring& subkey, DWORD* error) noexcept {
    return PreflightDescendantDacls(root, subkey, error);
}

RegistrySecurityOverride::RegistrySecurityOverride(
    HKEY root, const std::wstring& subkey, bool grant_inheritance) noexcept
    : root_(root), subkey_(subkey), grant_inheritance_(grant_inheritance) {
    if (!root_ || subkey_.empty()) {
        error_ = ERROR_INVALID_PARAMETER;
        return;
    }
    failure_stage_ = 1;
    if (!EnableRequiredPrivileges()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        RestorePrivileges();
        error_ = failure;
        return;
    }
    failure_stage_ = 2;
    if (!OpenTargetKey()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        RestorePrivileges();
        error_ = failure;
        return;
    }
    if (!CaptureOriginalDescriptor()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        // If the target handle was opened, the adapter may still need to apply
        // its separately captured immutable baseline descriptor. Keep the
        // required token privileges until that explicit restore or destruction.
        if (!key_) RestorePrivileges();
        error_ = failure;
        return;
    }
    if (grant_inheritance_) {
        failure_stage_ = 23;
        DWORD preflight_error = ERROR_SUCCESS;
        if (!PreflightDescendantDaclsFromKey(key_, &preflight_error)) {
            // This preflight is read-only. Do not write the unchanged Registry
            // descriptor during destruction after a rejected preflight.
            // No mutation occurred, but the adapter may still need to apply
            // the independent immutable child descriptor after parent restore.
            error_ = preflight_error;
            return;
        }
    }
    failure_stage_ = 3;
    mutation_started_ = true;
    if (!ApplyTemporaryOwnerAndDacl()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        // A partial Owner/DACL mutation must be rolled back before dropping
        // the privileges needed for recovery. Keep them only if rollback fails;
        // the destructor can then retry using the retained original handle.
        // Keep the token privileges and retained key handle alive until
        // the owner either applies its immutable baseline or destroys us.
        // A successful local rollback does not replace the later durable
        // baseline restore required after the parent ACL is restored.
        Restore();
        error_ = failure;
    }
}

RegistrySecurityOverride::~RegistrySecurityOverride() {
    const bool registry_restored = Restore();
    if (!registry_restored) {
        // This is the final attempt: the target handle is about to close, so
        // the host must be told that the original Registry descriptor may
        // remain unrestored and cannot be retried through this object.
        const DWORD restore_failure_stage = failure_stage_;
        const DWORD restore_error = error_;
        diagnostics::WriteDiagnosticLog(
            L"RegistrySecurityOverride", L"RestoreFinal",
            L"FATAL",
            L"target=" + subkey_ +
            L" failure_stage=" + std::to_wstring(restore_failure_stage) +
            L" win32=" + std::to_wstring(restore_error) +
            L" target_handle_present=" + std::to_wstring(key_ ? 1 : 0) +
            L" mutation_started=" + std::to_wstring(mutation_started_ ? 1 : 0) +
            L" original_descriptor_captured=" +
            std::to_wstring(original_descriptor_.empty() ? 0 : 1) +
            L" original_descriptor_may_remain_unrestored=1");
    }
    if (!RestorePrivileges()) {
        const std::wstring detail =
            L"Final process-token privilege restoration failed; failure_stage=" +
            std::to_wstring(privilege_restore_failure_stage_) +
            L"; win32_error=" + std::to_wstring(privilege_restore_error_) +
            L"; process token state may remain modified. The host process must not continue normal work.";
        diagnostics::WriteDiagnosticLog(
            L"RegistrySecurityOverride", L"RestorePrivileges",
            L"FATAL", detail);
        if (token_) {
            CloseHandle(token_);
            token_ = nullptr;
        }
    }
    if (key_) { RegCloseKey(key_); key_ = nullptr; }
}

bool RegistrySecurityOverride::EnableRequiredPrivileges() noexcept {
    failure_stage_ = 10;
    if (!OpenProcessToken(GetCurrentProcess(),
            TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &token_)) {
        error_ = GetLastError();
        return false;
    }
    failure_stage_ = 11;
    if (!EnablePrivilege(token_, L"SeBackupPrivilege",
                         &previous_backup_,
                         &backup_changed_, &error_, &failure_stage_,
                         &adjust_returned_true_, &adjust_last_error_))
        return false;
    failure_stage_ = 12;
    if (!EnablePrivilege(token_, L"SeRestorePrivilege", &previous_restore_,
                         &restore_changed_, &error_, &failure_stage_,
                         &adjust_returned_true_, &adjust_last_error_))
        return false;
    return true;
}

bool RegistrySecurityOverride::RestorePrivileges() noexcept {
    if (!token_) {
        restore_changed_ = false;
        backup_changed_ = false;
        return true;
    }

    bool restored = true;
    if (restore_changed_) {
        SetLastError(ERROR_SUCCESS);
        const BOOL adjusted = AdjustTokenPrivilegesCall(
            token_, FALSE, &previous_restore_, 0, nullptr, nullptr);
        const DWORD status = GetLastError();
        if (adjusted && status == ERROR_SUCCESS) {
            restore_changed_ = false;
        } else {
            restored = false;
            privilege_restore_error_ = status;
            privilege_restore_failure_stage_ = 13;
            if (error_ == ERROR_SUCCESS)
                error_ = status;
            failure_stage_ = 13;
        }
    }

    if (backup_changed_) {
        SetLastError(ERROR_SUCCESS);
        const BOOL adjusted = AdjustTokenPrivilegesCall(
            token_, FALSE, &previous_backup_, 0, nullptr, nullptr);
        const DWORD status = GetLastError();
        if (adjusted && status == ERROR_SUCCESS) {
            backup_changed_ = false;
        } else {
            restored = false;
            privilege_restore_error_ = status;
            privilege_restore_failure_stage_ = 14;
            if (error_ == ERROR_SUCCESS)
                error_ = status;
            failure_stage_ = 14;
        }
    }

    // Keep the token handle and outstanding previous-state snapshots when
    // either restoration fails. The owner may retry while the object is alive;
    // the destructor records a fatal diagnostic and closes the handle if the
    // final attempt still fails.
    if (!backup_changed_ && !restore_changed_) {
        CloseHandle(token_);
        token_ = nullptr;
    }
    return restored && !backup_changed_ && !restore_changed_;
}

bool RegistrySecurityOverride::OpenTargetKey() noexcept {
    failure_stage_ = 19;
    if (key_) return true;
    DWORD disposition = 0;
    const LONG status = RegCreateKeyExW(
        root_, subkey_.c_str(), 0, nullptr, REG_OPTION_BACKUP_RESTORE,
        0, nullptr, &key_, &disposition);
    if (status != ERROR_SUCCESS) {
        key_ = nullptr;
        error_ = static_cast<DWORD>(status);
        return false;
    }
    if (disposition != REG_OPENED_EXISTING_KEY) {
        RegCloseKey(key_);
        key_ = nullptr;
        error_ = ERROR_FILE_NOT_FOUND;
        return false;
    }
    return true;
}

bool RegistrySecurityOverride::CaptureOriginalDescriptor() noexcept {
    failure_stage_ = 20;
    if (!key_) { error_ = ERROR_INVALID_HANDLE; return false; }
    failure_stage_ = 21;
    DWORD bytes = 0;
    LONG status = RegGetKeySecurity(key_, kOwnerGroupDacl, nullptr, &bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || bytes == 0 ||
        bytes > kMaximumSecurityDescriptorBytes) {
        error_ = status == ERROR_SUCCESS ? ERROR_INVALID_DATA : static_cast<DWORD>(status);
        return false;
    }
    failure_stage_ = 22;
    try {
        original_descriptor_.resize(bytes);
    } catch (...) {
        error_ = ERROR_NOT_ENOUGH_MEMORY;
        return false;
    }
    status = RegGetKeySecurity(key_, kOwnerGroupDacl,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(original_descriptor_.data()), &bytes);
    if (status != ERROR_SUCCESS) {
        original_descriptor_.clear();
        error_ = static_cast<DWORD>(status);
        return false;
    }
    original_descriptor_.resize(bytes);
    if (!IsValidSecurityDescriptor(original_descriptor_.data()) ||
        !IsUsableDaclDescriptor(original_descriptor_)) {
        original_descriptor_.clear();
        error_ = ERROR_INVALID_SECURITY_DESCR;
        return false;
    }
    return true;
}

bool RegistrySecurityOverride::ApplyTemporaryOwnerAndDacl() noexcept {
    failure_stage_ = 30;
    if (!key_) { error_ = ERROR_INVALID_HANDLE; return false; }

    PSID administrators = nullptr;
    if (!ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)) {
        error_ = GetLastError();
        return false;
    }

    // REG_OPTION_BACKUP_RESTORE access was verified with RegSetKeySecurity.
    // SetSecurityInfo's owner path was observed to return ACCESS_DENIED for
    // this handle, so use Registry security APIs for both owner and DACL.
    failure_stage_ = 31;
    SECURITY_DESCRIPTOR owner_absolute{};
    std::vector<std::uint8_t> owner_relative;
    if (!InitializeSecurityDescriptor(&owner_absolute, SECURITY_DESCRIPTOR_REVISION) ||
        !SetSecurityDescriptorOwner(&owner_absolute, administrators, FALSE)) {
        error_ = GetLastError();
        LocalFree(administrators);
        return false;
    }
    DWORD owner_bytes = 0;
    MakeSelfRelativeSD(&owner_absolute, nullptr, &owner_bytes);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || owner_bytes == 0) {
        error_ = GetLastError();
        LocalFree(administrators);
        return false;
    }
    try {
        owner_relative.resize(owner_bytes);
    } catch (...) {
        error_ = ERROR_NOT_ENOUGH_MEMORY;
        LocalFree(administrators);
        return false;
    }
    if (!MakeSelfRelativeSD(&owner_absolute,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(owner_relative.data()),
            &owner_bytes)) {
        error_ = GetLastError();
        LocalFree(administrators);
        return false;
    }

    const LONG owner_status = RegSetKeySecurity(
        key_, OWNER_SECURITY_INFORMATION,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(owner_relative.data()));
    if (owner_status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = static_cast<DWORD>(owner_status);
        return false;
    }
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (g_fail_after_owner_mutation_for_testing) {
        g_fail_after_owner_mutation_for_testing = false;
        LocalFree(administrators);
        error_ = ERROR_ACCESS_DENIED;
        failure_stage_ = 34;
        return false;
    }
#endif

    failure_stage_ = 32;
    PACL old_dacl = nullptr;
    PSECURITY_DESCRIPTOR current_descriptor = nullptr;
    const DWORD query_status = GetSecurityInfo(
        key_, SE_REGISTRY_KEY, DACL_SECURITY_INFORMATION,
        nullptr, nullptr, &old_dacl, nullptr, &current_descriptor);
    if (query_status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = query_status;
        return false;
    }

    EXPLICIT_ACCESSW grant{};
    grant.grfAccessPermissions = KEY_CREATE_SUB_KEY | KEY_SET_VALUE;
    grant.grfAccessMode = SET_ACCESS;
    grant.grfInheritance = grant_inheritance_
        ? SUB_CONTAINERS_AND_OBJECTS_INHERIT : NO_INHERITANCE;
    grant.Trustee.TrusteeForm = TRUSTEE_IS_SID;
    grant.Trustee.TrusteeType = TRUSTEE_IS_WELL_KNOWN_GROUP;
    grant.Trustee.ptstrName = static_cast<LPWSTR>(administrators);

    failure_stage_ = 33;
    PACL updated_dacl = nullptr;
    const DWORD acl_status = SetEntriesInAclW(1, &grant, old_dacl, &updated_dacl);
    DWORD apply_status = acl_status;
    if (acl_status == ERROR_SUCCESS) {
        SECURITY_DESCRIPTOR_CONTROL original_control = 0;
        DWORD original_revision = 0;
        if (!IsValidSecurityDescriptor(original_descriptor_.data()) ||
            !GetSecurityDescriptorControl(
                reinterpret_cast<PSECURITY_DESCRIPTOR>(
                    original_descriptor_.data()),
                &original_control, &original_revision)) {
            apply_status = GetLastError();
            if (apply_status == ERROR_SUCCESS)
                apply_status = ERROR_INVALID_SECURITY_DESCR;
        } else {
            // Use SetSecurityInfo for both inheriting and non-inheriting
            // grants. ACE inheritance flags decide propagation; these control
            // flags preserve the target's original DACL protection state.
            const SECURITY_INFORMATION protection =
                (original_control & SE_DACL_PROTECTED)
                    ? PROTECTED_DACL_SECURITY_INFORMATION
                    : UNPROTECTED_DACL_SECURITY_INFORMATION;
            apply_status = SetSecurityInfo(
                key_, SE_REGISTRY_KEY,
                DACL_SECURITY_INFORMATION | protection,
                nullptr, nullptr, updated_dacl, nullptr);
        }
    }

    if (updated_dacl) LocalFree(updated_dacl);
    if (current_descriptor) LocalFree(current_descriptor);
    LocalFree(administrators);
    if (apply_status != ERROR_SUCCESS) {
        error_ = apply_status;
        return false;
    }
    active_ = true;
    return true;
}

bool RegistrySecurityOverride::RestoreTo(
    const std::vector<std::uint8_t>& descriptor) noexcept {
    failure_stage_ = 40;
    if (!key_ || descriptor.empty() ||
        descriptor.size() > kMaximumSecurityDescriptorBytes) {
        error_ = ERROR_INVALID_PARAMETER;
        return false;
    }

    auto* security_descriptor = reinterpret_cast<PSECURITY_DESCRIPTOR>(
        const_cast<std::uint8_t*>(descriptor.data()));
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    PSID owner = nullptr;
    PSID group = nullptr;
    BOOL owner_defaulted = FALSE;
    BOOL group_defaulted = FALSE;
    BOOL dacl_present = FALSE;
    BOOL dacl_defaulted = FALSE;
    PACL dacl = nullptr;
    if (!IsValidSecurityDescriptor(security_descriptor) ||
        !GetSecurityDescriptorControl(security_descriptor, &control, &revision) ||
        (control & SE_SELF_RELATIVE) == 0 ||
        !GetSecurityDescriptorOwner(security_descriptor, &owner, &owner_defaulted) ||
        !owner || !IsValidSid(owner) ||
        !GetSecurityDescriptorGroup(security_descriptor, &group, &group_defaulted) ||
        !group || !IsValidSid(group) ||
        !GetSecurityDescriptorDacl(security_descriptor, &dacl_present,
                                   &dacl, &dacl_defaulted) ||
        (dacl_present && dacl && !IsValidAcl(dacl))) {
        error_ = ERROR_INVALID_SECURITY_DESCR;
        return false;
    }

    // Restore and verify through the retained handle. If the original key was
    // deleted, this handle cannot silently retarget a same-path replacement.
    failure_stage_ = 41;
    LONG status = RegSetKeySecurity(key_, kOwnerGroupDacl, security_descriptor);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }

    failure_stage_ = 42;
    DWORD verified_bytes = 0;
    status = RegGetKeySecurity(key_, kOwnerGroupDacl, nullptr, &verified_bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || verified_bytes == 0 ||
        verified_bytes > kMaximumSecurityDescriptorBytes) {
        error_ = status == ERROR_SUCCESS ? ERROR_INVALID_DATA
                                         : static_cast<DWORD>(status);
        return false;
    }
    failure_stage_ = 43;
    std::vector<std::uint8_t> verified_descriptor;
    try {
        verified_descriptor.resize(verified_bytes);
    } catch (...) {
        error_ = ERROR_NOT_ENOUGH_MEMORY;
        return false;
    }
    status = RegGetKeySecurity(key_, kOwnerGroupDacl,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(verified_descriptor.data()),
        &verified_bytes);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    verified_descriptor.resize(verified_bytes);
    failure_stage_ = 44;
    if (!EquivalentSecurityDescriptors(descriptor, verified_descriptor)) {
        error_ = ERROR_INVALID_DATA;
        return false;
    }
    restored_ = true;
    durable_restore_completed_ = true;
    active_ = false;
    error_ = ERROR_SUCCESS;
    return true;
}

bool RegistrySecurityOverride::RestoreToWithInheritance(
    const std::vector<std::uint8_t>& descriptor) noexcept {
    failure_stage_ = 50;
    if (!key_ || !grant_inheritance_ || descriptor.empty() ||
        descriptor.size() > kMaximumSecurityDescriptorBytes) {
        error_ = ERROR_INVALID_PARAMETER;
        return false;
    }

    auto* security_descriptor = reinterpret_cast<PSECURITY_DESCRIPTOR>(
        const_cast<std::uint8_t*>(descriptor.data()));
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    PSID owner = nullptr;
    PSID group = nullptr;
    BOOL owner_defaulted = FALSE;
    BOOL group_defaulted = FALSE;
    BOOL dacl_present = FALSE;
    BOOL dacl_defaulted = FALSE;
    PACL dacl = nullptr;
    if (!IsValidSecurityDescriptor(security_descriptor) ||
        !GetSecurityDescriptorControl(security_descriptor, &control, &revision) ||
        (control & SE_SELF_RELATIVE) == 0 ||
        !GetSecurityDescriptorOwner(security_descriptor, &owner, &owner_defaulted) ||
        !owner || !IsValidSid(owner) ||
        !GetSecurityDescriptorGroup(security_descriptor, &group, &group_defaulted) ||
        !group || !IsValidSid(group) ||
        !GetSecurityDescriptorDacl(security_descriptor, &dacl_present,
                                   &dacl, &dacl_defaulted) ||
        !dacl_present || !dacl || !IsValidAcl(dacl)) {
        error_ = ERROR_INVALID_SECURITY_DESCR;
        return false;
    }

    failure_stage_ = 51;
    DWORD preflight_error = ERROR_SUCCESS;
    if (!PreflightDescendantDaclsFromKey(key_, &preflight_error)) {
        error_ = preflight_error;
        return false;
    }

    // Publish inheritance and then restore the exact descriptor on the same
    // target object. Descendant handles remain independently opened children.
    const SECURITY_INFORMATION dacl_protection =
        (control & SE_DACL_PROTECTED)
            ? PROTECTED_DACL_SECURITY_INFORMATION
            : UNPROTECTED_DACL_SECURITY_INFORMATION;
    failure_stage_ = 52;
    const DWORD propagation_status = SetSecurityInfo(
        key_, SE_REGISTRY_KEY,
        DACL_SECURITY_INFORMATION | dacl_protection,
        nullptr, nullptr, dacl, nullptr);
    if (propagation_status != ERROR_SUCCESS) {
        error_ = propagation_status;
        return false;
    }

    failure_stage_ = 53;
    LONG status = RegSetKeySecurity(key_, kOwnerGroupDacl, security_descriptor);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }

    failure_stage_ = 54;
    DWORD verified_bytes = 0;
    status = RegGetKeySecurity(key_, kOwnerGroupDacl, nullptr, &verified_bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || verified_bytes == 0 ||
        verified_bytes > kMaximumSecurityDescriptorBytes) {
        error_ = status == ERROR_SUCCESS ? ERROR_INVALID_DATA
                                         : static_cast<DWORD>(status);
        return false;
    }
    failure_stage_ = 55;
    std::vector<std::uint8_t> verified_descriptor;
    try {
        verified_descriptor.resize(verified_bytes);
    } catch (...) {
        error_ = ERROR_NOT_ENOUGH_MEMORY;
        return false;
    }
    status = RegGetKeySecurity(key_, kOwnerGroupDacl,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(verified_descriptor.data()),
        &verified_bytes);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    verified_descriptor.resize(verified_bytes);
    failure_stage_ = 56;
    if (!EquivalentSecurityDescriptors(descriptor, verified_descriptor)) {
        error_ = ERROR_INVALID_DATA;
        return false;
    }

    restored_ = true;
    durable_restore_completed_ = true;
    active_ = false;
    error_ = ERROR_SUCCESS;
    return true;
}

bool RegistrySecurityOverride::Restore() noexcept {
    failure_stage_ = 60;
    if (restored_) {
        active_ = false;
        return true;
    }
    if (original_descriptor_.empty()) {
        active_ = false;
        return true;
    }
    if (!mutation_started_) {
        // No temporary mutation needs rollback, but retain the captured
        // descriptor/handle so the caller can still apply an immutable
        // independent baseline after parent ACL inheritance is restored.
        active_ = false;
        return true;
    }
    if (!key_) {
        error_ = ERROR_INVALID_HANDLE;
        return false;
    }
    if ((active_ || restore_pending()) && grant_inheritance_)
        return RestoreToWithInheritance(original_descriptor_);

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (g_fail_next_restore_for_testing) {
        g_fail_next_restore_for_testing = false;
        failure_stage_ = 62;
        error_ = ERROR_ACCESS_DENIED;
        return false;
    }
#endif
    failure_stage_ = 61;
    const LONG status = RegSetKeySecurity(
        key_, kOwnerGroupDacl,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(original_descriptor_.data()));
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    restored_ = true;
    active_ = false;
    error_ = ERROR_SUCCESS;
    return true;
}

} // namespace micbridge::platform::windows
