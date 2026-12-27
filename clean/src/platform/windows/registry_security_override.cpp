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

bool EnablePrivilege(HANDLE token, const wchar_t* name,
                     TOKEN_PRIVILEGES* previous, bool* changed,
                     DWORD* error) noexcept {
    if (!previous || !changed || !error) return false;
    LUID luid{};
    if (!LookupPrivilegeValueW(nullptr, name, &luid)) {
        *error = GetLastError();
        return false;
    }
    TOKEN_PRIVILEGES requested{};
    requested.PrivilegeCount = 1;
    requested.Privileges[0].Luid = luid;
    requested.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    SetLastError(ERROR_SUCCESS);
    if (!AdjustTokenPrivileges(token, FALSE, &requested, sizeof(*previous),
                               previous, nullptr)) {
        *error = GetLastError();
        return false;
    }
    const DWORD status = GetLastError();
    if (status != ERROR_SUCCESS) {
        *error = status;
        return false;
    }
    *changed = true;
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
    if (!EnableRequiredPrivileges() || !CaptureOriginalDescriptor() ||
        !ApplyTemporaryOwnerAndDacl()) {
        const DWORD failure = error_ == ERROR_SUCCESS ? ERROR_ACCESS_DENIED : error_;
        Restore();
        error_ = failure;
    }
}

RegistrySecurityOverride::~RegistrySecurityOverride() {
    if (!Restore()) RestorePrivileges();
}

bool RegistrySecurityOverride::EnableRequiredPrivileges() noexcept {
    if (!OpenProcessToken(GetCurrentProcess(),
            TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &token_)) {
        error_ = GetLastError();
        return false;
    }
    if (!EnablePrivilege(token_, L"SeTakeOwnershipPrivilege",
                         &previous_take_ownership_,
                         &take_ownership_changed_, &error_))
        return false;
    if (!EnablePrivilege(token_, L"SeRestorePrivilege", &previous_restore_,
                         &restore_changed_, &error_))
        return false;
    return true;
}

bool RegistrySecurityOverride::RestorePrivileges() noexcept {
    if (!token_) return true;
    auto restore_one = [this](const TOKEN_PRIVILEGES& previous, bool* changed) noexcept {
        if (!*changed) return true;
        SetLastError(ERROR_SUCCESS);
        if (!AdjustTokenPrivileges(token_, FALSE,
                const_cast<TOKEN_PRIVILEGES*>(&previous), 0, nullptr, nullptr)) {
            error_ = GetLastError();
            return false;
        }
        const DWORD status = GetLastError();
        if (status != ERROR_SUCCESS) {
            error_ = status;
            return false;
        }
        *changed = false;
        return true;
    };
    const bool restore_ok = restore_one(previous_restore_, &restore_changed_);
    const bool take_ok = restore_one(previous_take_ownership_, &take_ownership_changed_);
    if (!restore_ok || !take_ok) return false;
    CloseHandle(token_);
    token_ = nullptr;
    return true;
}

bool RegistrySecurityOverride::CaptureOriginalDescriptor() noexcept {
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(root_, subkey_.c_str(), 0, READ_CONTROL, &key);
    if (status != ERROR_SUCCESS) {
        error_ = static_cast<DWORD>(status);
        return false;
    }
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
    PSID administrators = nullptr;
    if (!ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)) {
        error_ = GetLastError();
        return false;
    }

    HKEY owner_key = nullptr;
    LONG status = RegOpenKeyExW(root_, subkey_.c_str(), 0, WRITE_OWNER, &owner_key);
    if (status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = static_cast<DWORD>(status);
        return false;
    }
    const DWORD owner_status = SetSecurityInfo(owner_key, SE_REGISTRY_KEY,
        OWNER_SECURITY_INFORMATION, administrators, nullptr, nullptr, nullptr);
    RegCloseKey(owner_key);
    if (owner_status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = owner_status;
        return false;
    }

    HKEY dacl_key = nullptr;
    status = RegOpenKeyExW(root_, subkey_.c_str(), 0,
                           READ_CONTROL | WRITE_DAC, &dacl_key);
    if (status != ERROR_SUCCESS) {
        LocalFree(administrators);
        error_ = static_cast<DWORD>(status);
        return false;
    }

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

    PACL updated_dacl = nullptr;
    const DWORD acl_status = SetEntriesInAclW(1, &grant, old_dacl, &updated_dacl);
    DWORD apply_status = acl_status;
    if (acl_status == ERROR_SUCCESS) {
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

bool RegistrySecurityOverride::Restore() noexcept {
    if (!restored_ && !original_descriptor_.empty()) {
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
    } else if (original_descriptor_.empty()) {
        restored_ = true;
        active_ = false;
    }
    return RestorePrivileges();
}

} // namespace micbridge::platform::windows
