#include "platform/windows/registry_security_override.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <aclapi.h>
#include <sddl.h>

#include <algorithm>
#include <limits>

namespace micbridge::platform::windows {
namespace {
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
    const BOOL adjust_result = AdjustTokenPrivileges(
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

RegistrySecurityOverride::RegistrySecurityOverride(
    HKEY root, const std::wstring& subkey) noexcept
    : root_(root), subkey_(subkey) {
    if (!root_ || subkey_.empty()) {
        error_ = ERROR_INVALID_PARAMETER;
        return;
    }
    failure_stage_ = 1;
    if (!EnableRequiredPrivileges()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        error_ = failure;
        return;
    }
    failure_stage_ = 2;
    if (!CaptureOriginalDescriptor()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        error_ = failure;
        return;
    }
    failure_stage_ = 3;
    if (!ApplyTemporaryOwnerAndDacl()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        error_ = failure;
    }
}

RegistrySecurityOverride::~RegistrySecurityOverride() {
    Restore();
    RestorePrivileges();
}

bool RegistrySecurityOverride::EnableRequiredPrivileges() noexcept {
    failure_stage_ = 10;
    if (!OpenProcessToken(GetCurrentProcess(),
            TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &token_)) {
        error_ = GetLastError();
        return false;
    }
    failure_stage_ = 11;
    if (!EnablePrivilege(token_, L"SeTakeOwnershipPrivilege",
                         &previous_take_ownership_,
                         &take_ownership_changed_, &error_, &failure_stage_,
                         &adjust_returned_true_, &adjust_last_error_))
        return false;
    failure_stage_ = 12;
    if (!EnablePrivilege(token_, L"SeRestorePrivilege", &previous_restore_,
                         &restore_changed_, &error_, &failure_stage_,
                         &adjust_returned_true_, &adjust_last_error_))
        return false;
    return true;
}

void RegistrySecurityOverride::RestorePrivileges() noexcept {
    if (token_) {
        if (restore_changed_)
            AdjustTokenPrivileges(token_, FALSE, &previous_restore_, 0, nullptr, nullptr);
        if (take_ownership_changed_)
            AdjustTokenPrivileges(token_, FALSE, &previous_take_ownership_, 0, nullptr, nullptr);
        CloseHandle(token_);
        token_ = nullptr;
    }
    restore_changed_ = false;
    take_ownership_changed_ = false;
}

bool RegistrySecurityOverride::CaptureOriginalDescriptor() noexcept {
    failure_stage_ = 20;
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(root_, subkey_.c_str(), 0, READ_CONTROL, &key);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    failure_stage_ = 21;
    DWORD bytes = 0;
    status = RegGetKeySecurity(key,
        OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
            DACL_SECURITY_INFORMATION,
        nullptr, &bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || bytes == 0 ||
        bytes > kMaximumSecurityDescriptorBytes) {
        RegCloseKey(key);
        error_ = status == ERROR_SUCCESS ? ERROR_INVALID_DATA : static_cast<DWORD>(status);
        return false;
    }
    failure_stage_ = 22;
    original_descriptor_.resize(bytes);
    status = RegGetKeySecurity(key,
        OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
            DACL_SECURITY_INFORMATION,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(original_descriptor_.data()),
        &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
        original_descriptor_.clear();
        error_ = static_cast<DWORD>(status);
        return false;
    }
    original_descriptor_.resize(bytes);
    if (!IsValidSecurityDescriptor(original_descriptor_.data())) {
        original_descriptor_.clear();
        error_ = ERROR_INVALID_SECURITY_DESCR;
        return false;
    }
    return true;
}

bool RegistrySecurityOverride::ApplyTemporaryOwnerAndDacl() noexcept {
    failure_stage_ = 30;
    PSID administrators = nullptr;
    if (!ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)) {
        error_ = GetLastError();
        return false;
    }

    failure_stage_ = 31;
    HKEY owner_key = nullptr;
    LONG status = RegOpenKeyExW(root_, subkey_.c_str(), 0, WRITE_OWNER, &owner_key);
    if (status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = static_cast<DWORD>(status);
        return false;
    }
    failure_stage_ = 32;
    const DWORD owner_status = SetSecurityInfo(owner_key, SE_REGISTRY_KEY,
        OWNER_SECURITY_INFORMATION, administrators, nullptr, nullptr, nullptr);
    RegCloseKey(owner_key);
    if (owner_status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = owner_status;
        return false;
    }

    failure_stage_ = 33;
    HKEY dacl_key = nullptr;
    status = RegOpenKeyExW(root_, subkey_.c_str(), 0,
                           READ_CONTROL | WRITE_DAC, &dacl_key);
    if (status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = static_cast<DWORD>(status);
        return false;
    }

    failure_stage_ = 34;
    PACL old_dacl = nullptr;
    PSECURITY_DESCRIPTOR current_descriptor = nullptr;
    const DWORD query_status = GetSecurityInfo(dacl_key, SE_REGISTRY_KEY,
        DACL_SECURITY_INFORMATION, nullptr, nullptr, &old_dacl, nullptr,
        &current_descriptor);
    if (query_status != ERROR_SUCCESS) {
        RegCloseKey(dacl_key);
        LocalFree(administrators);
        error_ = query_status;
        return false;
    }

    EXPLICIT_ACCESSW grant{};
    grant.grfAccessPermissions = KEY_CREATE_SUB_KEY | KEY_SET_VALUE;
    grant.grfAccessMode = SET_ACCESS;
    grant.grfInheritance = SUB_CONTAINERS_AND_OBJECTS_INHERIT;
    grant.Trustee.TrusteeForm = TRUSTEE_IS_SID;
    grant.Trustee.TrusteeType = TRUSTEE_IS_WELL_KNOWN_GROUP;
    grant.Trustee.ptstrName = static_cast<LPWSTR>(administrators);

    failure_stage_ = 35;
    PACL updated_dacl = nullptr;
    const DWORD acl_status = SetEntriesInAclW(1, &grant, old_dacl, &updated_dacl);
    DWORD apply_status = acl_status;
    if (acl_status == ERROR_SUCCESS) {
        failure_stage_ = 36;
        apply_status = SetSecurityInfo(dacl_key, SE_REGISTRY_KEY,
            DACL_SECURITY_INFORMATION, nullptr, nullptr, updated_dacl, nullptr);
    }

    if (updated_dacl) LocalFree(updated_dacl);
    if (current_descriptor) LocalFree(current_descriptor);
    RegCloseKey(dacl_key);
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
    if (!active_ || descriptor.empty() ||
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

    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(root_, subkey_.c_str(), 0,
                                READ_CONTROL | WRITE_DAC | WRITE_OWNER, &key);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    // SetSecurityInfo uses the current inheritance model and propagates
    // changed inheritable ACEs to existing child keys. RegSetKeySecurity does
    // not propagate them, which can leave the temporary parent grant copied
    // into a newly-created FxProperties key.
    if (!dacl_present) {
        RegCloseKey(key);
        error_ = ERROR_NOT_SUPPORTED;
        return false; // Do not silently turn an absent DACL into a NULL DACL.
    }
    SECURITY_INFORMATION security_information = kOwnerGroupDacl;
    security_information |= (control & SE_DACL_PROTECTED)
        ? PROTECTED_DACL_SECURITY_INFORMATION
        : UNPROTECTED_DACL_SECURITY_INFORMATION;
    const DWORD apply_status = SetSecurityInfo(
        key, SE_REGISTRY_KEY, security_information, owner, group, dacl, nullptr);
    if (apply_status != ERROR_SUCCESS) {
        RegCloseKey(key);
        error_ = apply_status;
        return false;
    }

    // Keep the original live descriptor available for destructor rollback
    // until the durable baseline has been read back and verified.
    DWORD verified_bytes = 0;
    status = RegGetKeySecurity(key, kOwnerGroupDacl, nullptr, &verified_bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || verified_bytes == 0 ||
        verified_bytes > kMaximumSecurityDescriptorBytes) {
        RegCloseKey(key);
        error_ = status == ERROR_SUCCESS ? ERROR_INVALID_DATA
                                         : static_cast<DWORD>(status);
        return false;
    }
    std::vector<std::uint8_t> verified_descriptor(verified_bytes);
    status = RegGetKeySecurity(key, kOwnerGroupDacl,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(verified_descriptor.data()),
        &verified_bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    verified_descriptor.resize(verified_bytes);
    if (!EquivalentSecurityDescriptors(descriptor, verified_descriptor)) {
        error_ = ERROR_INVALID_DATA;
        return false;
    }

    restored_ = true;
    active_ = false;
    error_ = ERROR_SUCCESS;
    return true;
}

bool RegistrySecurityOverride::Restore() noexcept {
    if (restored_ || original_descriptor_.empty()) {
        restored_ = true;
        active_ = false;
        return true;
    }
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(root_, subkey_.c_str(), 0,
                                WRITE_DAC | WRITE_OWNER, &key);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    status = RegSetKeySecurity(key,
        OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
            DACL_SECURITY_INFORMATION,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(original_descriptor_.data()));
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
    restored_ = true;
    active_ = false;
    return true;
}

} // namespace micbridge::platform::windows
