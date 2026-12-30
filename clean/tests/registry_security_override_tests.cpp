#include "platform/windows/registry_security_override.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <securitybaseapi.h>
#include <aclapi.h>
#include <sddl.h>

#include <cstdio>
#include <fstream>
#include <iterator>
#include <filesystem>
#include <cstring>
#include <string>
#include <vector>

namespace {
int failures = 0;
void Check(bool condition, const char* message) {
    if (!condition) {
        std::printf("FAIL: %s\n", message);
        ++failures;
    }
}

bool CaptureDescriptor(HKEY key, std::vector<std::uint8_t>* bytes) {
    DWORD size = 0;
    LONG status = RegGetKeySecurity(key,
        OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
            DACL_SECURITY_INFORMATION, nullptr, &size);
    if (status != ERROR_INSUFFICIENT_BUFFER || size == 0 || size > 64 * 1024)
        return false;
    bytes->resize(size);
    status = RegGetKeySecurity(key,
        OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
            DACL_SECURITY_INFORMATION,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(bytes->data()), &size);
    if (status != ERROR_SUCCESS) return false;
    bytes->resize(size);
    return true;
}

bool BuildOwnerOnlyDescriptor(PSID owner, std::vector<std::uint8_t>* bytes) {
    if (!owner || !bytes) return false;
    SECURITY_DESCRIPTOR absolute{};
    if (!InitializeSecurityDescriptor(&absolute, SECURITY_DESCRIPTOR_REVISION) ||
        !SetSecurityDescriptorOwner(&absolute, owner, FALSE))
        return false;
    DWORD required = 0;
    MakeSelfRelativeSD(&absolute, nullptr, &required);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || required == 0)
        return false;
    bytes->resize(required);
    return MakeSelfRelativeSD(&absolute,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(bytes->data()), &required) != FALSE;
}

bool BuildGroupOnlyDescriptor(PSID group, std::vector<std::uint8_t>* bytes) {
    if (!group || !bytes) return false;
    SECURITY_DESCRIPTOR absolute{};
    if (!InitializeSecurityDescriptor(&absolute, SECURITY_DESCRIPTOR_REVISION) ||
        !SetSecurityDescriptorGroup(&absolute, group, FALSE))
        return false;
    DWORD required = 0;
    MakeSelfRelativeSD(&absolute, nullptr, &required);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || required == 0)
        return false;
    bytes->resize(required);
    return MakeSelfRelativeSD(&absolute,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(bytes->data()), &required) != FALSE;
}

bool DescriptorsEquivalent(const std::vector<std::uint8_t>& left,
                          const std::vector<std::uint8_t>& right) {
    if (left.empty() || right.empty()) return false;
    auto* a = reinterpret_cast<PSECURITY_DESCRIPTOR>(
        const_cast<std::uint8_t*>(left.data()));
    auto* b = reinterpret_cast<PSECURITY_DESCRIPTOR>(
        const_cast<std::uint8_t*>(right.data()));
    PSID owner_a = nullptr, owner_b = nullptr, group_a = nullptr, group_b = nullptr;
    PACL dacl_a = nullptr, dacl_b = nullptr;
    BOOL owner_defaulted_a = FALSE, owner_defaulted_b = FALSE;
    BOOL group_defaulted_a = FALSE, group_defaulted_b = FALSE;
    BOOL dacl_present_a = FALSE, dacl_present_b = FALSE;
    BOOL dacl_defaulted_a = FALSE, dacl_defaulted_b = FALSE;
    SECURITY_DESCRIPTOR_CONTROL control_a = 0, control_b = 0;
    DWORD revision_a = 0, revision_b = 0;
    if (!GetSecurityDescriptorOwner(a, &owner_a, &owner_defaulted_a) ||
        !GetSecurityDescriptorOwner(b, &owner_b, &owner_defaulted_b) ||
        !GetSecurityDescriptorGroup(a, &group_a, &group_defaulted_a) ||
        !GetSecurityDescriptorGroup(b, &group_b, &group_defaulted_b) ||
        !GetSecurityDescriptorDacl(a, &dacl_present_a, &dacl_a, &dacl_defaulted_a) ||
        !GetSecurityDescriptorDacl(b, &dacl_present_b, &dacl_b, &dacl_defaulted_b) ||
        !GetSecurityDescriptorControl(a, &control_a, &revision_a) ||
        !GetSecurityDescriptorControl(b, &control_b, &revision_b))
        return false;
    if (!owner_a || !owner_b || !group_a || !group_b ||
        !EqualSid(owner_a, owner_b) || !EqualSid(group_a, group_b) ||
        dacl_present_a != dacl_present_b ||
        ((control_a ^ control_b) & SE_DACL_PROTECTED) != 0)
        return false;
    if (!dacl_present_a) return dacl_a == dacl_b;
    if (!dacl_a || !dacl_b) return dacl_a == dacl_b;
    ACL_SIZE_INFORMATION size_a{}, size_b{};
    if (!GetAclInformation(dacl_a, &size_a, sizeof(size_a), AclSizeInformation) ||
        !GetAclInformation(dacl_b, &size_b, sizeof(size_b), AclSizeInformation) ||
        size_a.AclBytesInUse != size_b.AclBytesInUse)
        return false;
    return std::memcmp(dacl_a, dacl_b, size_a.AclBytesInUse) == 0;
}

bool HasAdministratorsTemporaryRights(HKEY key) {
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (GetSecurityInfo(key, SE_REGISTRY_KEY, DACL_SECURITY_INFORMATION,
                        nullptr, nullptr, &dacl, nullptr, &descriptor) != ERROR_SUCCESS)
        return false;
    PSID administrators = nullptr;
    bool found = false;
    if (ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)) {
        ACL_SIZE_INFORMATION info{};
        if (GetAclInformation(dacl, &info, sizeof(info), AclSizeInformation)) {
            for (DWORD i = 0; i < info.AceCount; ++i) {
                void* raw = nullptr;
                if (!GetAce(dacl, i, &raw)) continue;
                auto* header = static_cast<ACE_HEADER*>(raw);
                if (header->AceType != ACCESS_ALLOWED_ACE_TYPE) continue;
                auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
                if (EqualSid(&ace->SidStart, administrators) &&
                    (ace->Mask & (KEY_CREATE_SUB_KEY | KEY_SET_VALUE)) ==
                        (KEY_CREATE_SUB_KEY | KEY_SET_VALUE) &&
                    (ace->Mask & KEY_ALL_ACCESS) != KEY_ALL_ACCESS &&
                    (header->AceFlags & (CONTAINER_INHERIT_ACE | OBJECT_INHERIT_ACE)) ==
                        (CONTAINER_INHERIT_ACE | OBJECT_INHERIT_ACE)) {
                    found = true;
                    break;
                }
            }
        }
        LocalFree(administrators);
    }
    if (descriptor) LocalFree(descriptor);
    return found;
}

bool IsDaclProtected(HKEY key) {
    std::vector<std::uint8_t> descriptor;
    if (!CaptureDescriptor(key, &descriptor)) return false;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    return GetSecurityDescriptorControl(
        reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor.data()),
        &control, &revision) != FALSE &&
        (control & SE_DACL_PROTECTED) != 0;
}

void TestOpenRegistryHandleIsolatedFromPathReplacement() {
    constexpr wchar_t path[] =
        L"Software\\\\MicBridgeAPO\\\\Tests\\\\RegistryHandleIdentity";
    HKEY original = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &original, &disposition);
    Check(status == ERROR_SUCCESS, "create registry identity fixture");
    if (status != ERROR_SUCCESS) return;

    status = RegSetValueExW(original, L"Identity", 0, REG_SZ,
        reinterpret_cast<const BYTE*>(L"original"),
        static_cast<DWORD>(sizeof(L"original")));
    Check(status == ERROR_SUCCESS, "write original registry identity value");

    status = RegDeleteKeyW(HKEY_CURRENT_USER, path);
    Check(status == ERROR_SUCCESS, "mark registry key deleted while original handle remains open");

    HKEY replacement = nullptr;
    status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS, nullptr, &replacement, &disposition);
    Check(status == ERROR_SUCCESS,
          "same-path replacement can be created while the deleted key handle remains open");
    if (status == ERROR_SUCCESS) {
        const DWORD replacement_value = 1;
        const LONG write_status = RegSetValueExW(
            replacement, L"ReplacementProbe", 0, REG_DWORD,
            reinterpret_cast<const BYTE*>(&replacement_value),
            sizeof(replacement_value));
        Check(write_status == ERROR_SUCCESS,
              "replacement key accepts its own value while original handle remains open");
        RegCloseKey(replacement);
    }

    // The original handle remains bound to the deleted object and must not
    // observe values written to a replacement that reuses the same path.
    DWORD type = 0, bytes = sizeof(DWORD);
    DWORD probe = 0;
    const LONG original_probe = RegQueryValueExW(
        original, L"ReplacementProbe", nullptr, &type,
        reinterpret_cast<BYTE*>(&probe), &bytes);
    Check(original_probe == ERROR_FILE_NOT_FOUND ||
              original_probe == ERROR_KEY_DELETED,
          "original handle remains isolated from values in the same-path replacement");

    RegCloseKey(original);

    replacement = nullptr;
    status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS, nullptr, &replacement, &disposition);
    Check(status == ERROR_SUCCESS,
          "same-path key can be created after the original handle is closed");
    if (status == ERROR_SUCCESS) RegCloseKey(replacement);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    RegDeleteKeyW(HKEY_CURRENT_USER, path);
}


bool EnableTestPrivilege(HANDLE token, const wchar_t* name,
                         TOKEN_PRIVILEGES* previous) {
    if (!token || !name || !previous) return false;
    LUID luid{};
    if (!LookupPrivilegeValueW(nullptr, name, &luid)) return false;
    TOKEN_PRIVILEGES requested{};
    requested.PrivilegeCount = 1;
    requested.Privileges[0].Luid = luid;
    requested.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    DWORD previous_bytes = 0;
    SetLastError(ERROR_SUCCESS);
    const BOOL adjusted = AdjustTokenPrivileges(
        token, FALSE, &requested, sizeof(*previous), previous, &previous_bytes);
    const DWORD error = GetLastError();
    return adjusted != FALSE && error == ERROR_SUCCESS &&
        previous_bytes >= sizeof(DWORD) + sizeof(LUID_AND_ATTRIBUTES) &&
        previous_bytes <= sizeof(*previous);
}

void TestSingleHandlePrivilegeAccessAndReplacement() {
    constexpr wchar_t suffix[] = L"RegistrySingleHandleProbe_";
    const std::wstring path = std::wstring(
        L"Software\\MicBridgeAPO\\Tests\\") + suffix +
        std::to_wstring(GetCurrentProcessId());

    HANDLE token = nullptr;
    TOKEN_PRIVILEGES previous_take{};
    TOKEN_PRIVILEGES previous_restore{};
    bool take_enabled = false;
    bool restore_enabled = false;
    HKEY setup = nullptr;
    HKEY key = nullptr;
    HKEY replacement = nullptr;
    PSID administrators = nullptr;
    PACL restricted_dacl = nullptr;
    PACL temporary_dacl = nullptr;
    std::vector<std::uint8_t> baseline;
    std::vector<std::uint8_t> replacement_before;
    bool path_created = false;
    bool baseline_restored = false;
    LONG status = ERROR_SUCCESS;

    do {
        status = RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0,
            KEY_ALL_ACCESS, nullptr, &setup, nullptr);
        Check(status == ERROR_SUCCESS, "create single-handle privilege fixture");
        if (status != ERROR_SUCCESS) break;
        path_created = true;

        Check(CaptureDescriptor(setup, &baseline),
              "capture single-handle fixture baseline descriptor");
        if (baseline.empty()) break;

        status = OpenProcessToken(GetCurrentProcess(),
            TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &token) ? ERROR_SUCCESS
                                                           : GetLastError();
        Check(status == ERROR_SUCCESS, "open process token for privilege probe");
        if (status != ERROR_SUCCESS) break;

        take_enabled = EnableTestPrivilege(
            token, L"SeTakeOwnershipPrivilege", &previous_take);
        Check(take_enabled, "enable SeTakeOwnershipPrivilege for single-handle probe");
        if (!take_enabled) break;

        restore_enabled = EnableTestPrivilege(
            token, L"SeRestorePrivilege", &previous_restore);
        Check(restore_enabled, "enable SeRestorePrivilege for single-handle probe");
        if (!restore_enabled) break;

        // Restrict the key to read/query for the current user. The subsequent
        // KEY_SET_VALUE open must therefore rely on the enabled restore privilege.
        DWORD token_bytes = 0;
        GetTokenInformation(token, TokenUser, nullptr, 0, &token_bytes);
        if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || token_bytes == 0) {
            Check(false, "query current-user SID size");
            break;
        }
        std::vector<std::uint8_t> token_user_bytes(token_bytes);
        if (!GetTokenInformation(token, TokenUser, token_user_bytes.data(),
                                 token_bytes, &token_bytes)) {
            Check(false, "read current-user SID");
            break;
        }
        auto* token_user = reinterpret_cast<TOKEN_USER*>(token_user_bytes.data());

        EXPLICIT_ACCESSW read_only{};
        read_only.grfAccessPermissions = READ_CONTROL | KEY_QUERY_VALUE;
        read_only.grfAccessMode = SET_ACCESS;
        read_only.grfInheritance = NO_INHERITANCE;
        read_only.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        read_only.Trustee.TrusteeType = TRUSTEE_IS_USER;
        read_only.Trustee.ptstrName = static_cast<LPWSTR>(token_user->User.Sid);
        DWORD acl_status = SetEntriesInAclW(1, &read_only, nullptr, &restricted_dacl);
        Check(acl_status == ERROR_SUCCESS, "build restrictive fixture DACL");
        if (acl_status != ERROR_SUCCESS) break;

        const DWORD restricted_status = SetSecurityInfo(
            setup, SE_REGISTRY_KEY,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            nullptr, nullptr, restricted_dacl, nullptr);
        Check(restricted_status == ERROR_SUCCESS,
              "restrict fixture DACL before privilege-based open");
        if (restricted_status != ERROR_SUCCESS) break;

        const REGSAM security_access = READ_CONTROL | WRITE_DAC | WRITE_OWNER;
        HKEY security_probe = nullptr;
        const LONG security_open_status = RegOpenKeyExW(
            HKEY_CURRENT_USER, path.c_str(), 0, security_access, &security_probe);
        if (security_probe) RegCloseKey(security_probe);
        std::printf("DIAGNOSTIC: privilege security-rights open win32=%ld access=0x%08lx\n",
                    security_open_status, static_cast<unsigned long>(security_access));

        HKEY value_probe = nullptr;
        const LONG value_open_status = RegOpenKeyExW(
            HKEY_CURRENT_USER, path.c_str(), 0, KEY_SET_VALUE, &value_probe);
        if (value_probe) RegCloseKey(value_probe);
        std::printf("DIAGNOSTIC: privilege KEY_SET_VALUE-only open win32=%ld\n",
                    value_open_status);

        const REGSAM requested_access = security_access | KEY_SET_VALUE | KEY_QUERY_VALUE;
        status = RegOpenKeyExW(HKEY_CURRENT_USER, path.c_str(), 0,
                               requested_access, &key);
        std::printf("DIAGNOSTIC: single-handle combined open win32=%ld access=0x%08lx\n",
                    status, static_cast<unsigned long>(requested_access));
        Check(status == ERROR_ACCESS_DENIED,
              "RegOpenKeyExW does not bypass the restricted DACL for KEY_SET_VALUE");
        if (status != ERROR_SUCCESS) break;

        status = ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)
            ? ERROR_SUCCESS : GetLastError();
        Check(status == ERROR_SUCCESS, "resolve Administrators SID for owner probe");
        if (status != ERROR_SUCCESS) break;

        DWORD security_status = SetSecurityInfo(
            key, SE_REGISTRY_KEY, OWNER_SECURITY_INFORMATION,
            administrators, nullptr, nullptr, nullptr);
        Check(security_status == ERROR_SUCCESS,
              "change registry key owner through the same opened handle");
        if (security_status != ERROR_SUCCESS) break;

        EXPLICIT_ACCESSW write_access{};
        write_access.grfAccessPermissions = READ_CONTROL | KEY_QUERY_VALUE | KEY_SET_VALUE;
        write_access.grfAccessMode = SET_ACCESS;
        write_access.grfInheritance = NO_INHERITANCE;
        write_access.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        write_access.Trustee.TrusteeType = TRUSTEE_IS_USER;
        write_access.Trustee.ptstrName = static_cast<LPWSTR>(token_user->User.Sid);
        acl_status = SetEntriesInAclW(1, &write_access, nullptr, &temporary_dacl);
        Check(acl_status == ERROR_SUCCESS, "build temporary write DACL");
        if (acl_status != ERROR_SUCCESS) break;

        security_status = SetSecurityInfo(
            key, SE_REGISTRY_KEY,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            nullptr, nullptr, temporary_dacl, nullptr);
        Check(security_status == ERROR_SUCCESS,
              "change registry key DACL through the same opened handle");
        if (security_status != ERROR_SUCCESS) break;

        constexpr wchar_t value_name[] = L"SingleHandleWrite";
        constexpr wchar_t value_data[] = L"written-through-original-handle";
        status = RegSetValueExW(key, value_name, 0, REG_SZ,
            reinterpret_cast<const BYTE*>(value_data),
            static_cast<DWORD>(sizeof(value_data)));
        Check(status == ERROR_SUCCESS,
              "write registry value through the same opened handle");
        if (status != ERROR_SUCCESS) break;

        wchar_t observed[64]{};
        DWORD observed_bytes = sizeof(observed);
        DWORD observed_type = 0;
        status = RegQueryValueExW(key, value_name, nullptr, &observed_type,
            reinterpret_cast<BYTE*>(observed), &observed_bytes);
        Check(status == ERROR_SUCCESS && observed_type == REG_SZ &&
                  std::wcscmp(observed, value_data) == 0,
              "verify value through the same opened handle");
        if (status != ERROR_SUCCESS || observed_type != REG_SZ ||
            std::wcscmp(observed, value_data) != 0) break;

        status = RegSetKeySecurity(key,
            OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
                DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(baseline.data()));
        Check(status == ERROR_SUCCESS,
              "restore original Owner, Group and DACL through the same opened handle");
        if (status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> restored;
        baseline_restored =
            CaptureDescriptor(key, &restored) && restored == baseline;
        Check(baseline_restored,
              "same-handle security restoration matches the original descriptor");

        // Delete the original path while its handle is still open, then create
        // a different replacement at that exact path. Operations on the old
        // handle must never be redirected to the replacement object.
        status = RegDeleteKeyW(HKEY_CURRENT_USER, path.c_str());
        Check(status == ERROR_SUCCESS,
              "delete original key while its verified handle remains open");
        if (status != ERROR_SUCCESS) break;

        status = RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0,
            KEY_ALL_ACCESS, nullptr, &replacement, nullptr);
        Check(status == ERROR_SUCCESS,
              "create same-path replacement while original handle remains open");
        if (status != ERROR_SUCCESS) break;

        security_status = SetSecurityInfo(
            replacement, SE_REGISTRY_KEY, OWNER_SECURITY_INFORMATION,
            administrators, nullptr, nullptr, nullptr);
        Check(security_status == ERROR_SUCCESS,
              "give replacement a distinguishable owner before old-handle restore probe");
        if (security_status != ERROR_SUCCESS) break;

        Check(CaptureDescriptor(replacement, &replacement_before),
              "capture replacement descriptor before old-handle restore probe");
        if (replacement_before.empty()) break;

        constexpr wchar_t late_name[] = L"MustNotReachReplacement";
        constexpr DWORD late_value = 0x4D425247;
        const LONG old_handle_write = RegSetValueExW(
            key, late_name, 0, REG_DWORD,
            reinterpret_cast<const BYTE*>(&late_value), sizeof(late_value));
        Check(old_handle_write == ERROR_SUCCESS ||
                  old_handle_write == ERROR_KEY_DELETED ||
                  old_handle_write == ERROR_FILE_NOT_FOUND,
              "post-replacement write stays on the original handle or fails as deleted");

        const LONG old_handle_restore = RegSetKeySecurity(
            key, OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
                DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(baseline.data()));
        Check(old_handle_restore == ERROR_SUCCESS ||
                  old_handle_restore == ERROR_KEY_DELETED ||
                  old_handle_restore == ERROR_FILE_NOT_FOUND,
              "post-replacement restore stays on the original handle or fails as deleted");

        std::vector<std::uint8_t> replacement_after;
        Check(CaptureDescriptor(replacement, &replacement_after) &&
                  replacement_after == replacement_before,
              "old-handle restore does not change the same-path replacement descriptor");

        DWORD late_type = 0;
        DWORD late_bytes = sizeof(DWORD);
        DWORD late_observed = 0;
        const LONG replacement_probe = RegQueryValueExW(
            replacement, late_name, nullptr, &late_type,
            reinterpret_cast<BYTE*>(&late_observed), &late_bytes);
        Check(replacement_probe == ERROR_FILE_NOT_FOUND,
              "old-handle write does not create a value in the same-path replacement");
    } while (false);

    // Keep the setup handle open as a recovery handle. If the probe exits
    // before the same-handle restore, use this already-authorized handle to
    // put the fixture descriptor back before deleting the leaf key.
    if (setup && !baseline.empty() && !baseline_restored) {
        const LONG recovery_status = RegSetKeySecurity(
            setup, OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
                DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(baseline.data()));
        if (recovery_status != ERROR_SUCCESS) {
            std::printf("DIAGNOSTIC: fixture descriptor recovery win32=%ld\n",
                        recovery_status);
            Check(false, "restore fixture descriptor through retained setup handle");
        }
    }
    if (replacement) RegCloseKey(replacement);
    if (key) RegCloseKey(key);
    if (setup) RegCloseKey(setup);
    if (path_created) {
        const LONG cleanup = RegDeleteKeyW(HKEY_CURRENT_USER, path.c_str());
        if (cleanup != ERROR_SUCCESS && cleanup != ERROR_FILE_NOT_FOUND &&
            cleanup != ERROR_PATH_NOT_FOUND) {
            std::printf("DIAGNOSTIC: single-handle fixture cleanup win32=%ld\n", cleanup);
            Check(false, "remove single-handle fixture leaf key");
        }
    }
    if (temporary_dacl) LocalFree(temporary_dacl);
    if (restricted_dacl) LocalFree(restricted_dacl);
    if (administrators) LocalFree(administrators);
    if (token) {
        if (restore_enabled)
            AdjustTokenPrivileges(token, FALSE, &previous_restore, 0, nullptr, nullptr);
        if (take_enabled)
            AdjustTokenPrivileges(token, FALSE, &previous_take, 0, nullptr, nullptr);
        CloseHandle(token);
    }
}


void TestBackupRestoreOptionSingleHandle() {
    constexpr wchar_t suffix[] = L"RegistryBackupRestoreProbe_";
    const std::wstring path = std::wstring(
        L"Software\\MicBridgeAPO\\Tests\\") + suffix +
        std::to_wstring(GetCurrentProcessId());

    HANDLE token = nullptr;
    TOKEN_PRIVILEGES previous_backup{};
    TOKEN_PRIVILEGES previous_restore{};
    bool backup_enabled = false;
    bool restore_enabled = false;
    HKEY setup = nullptr;
    HKEY key = nullptr;
    HKEY replacement = nullptr;
    PSID administrators = nullptr;
    PACL restricted_dacl = nullptr;
    PACL temporary_dacl = nullptr;
    std::vector<std::uint8_t> baseline;
    std::vector<std::uint8_t> restricted_baseline;
    std::vector<std::uint8_t> replacement_before;
    bool path_created = false;
    bool baseline_restored = false;
    LONG status = ERROR_SUCCESS;

    do {
        DWORD disposition = 0;
        status = RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0,
            KEY_ALL_ACCESS, nullptr, &setup, &disposition);
        Check(status == ERROR_SUCCESS, "create REG_OPTION_BACKUP_RESTORE fixture");
        if (status != ERROR_SUCCESS) break;
        path_created = true;

        Check(CaptureDescriptor(setup, &baseline),
              "capture backup/restore fixture baseline descriptor");
        if (baseline.empty()) break;

        status = OpenProcessToken(GetCurrentProcess(),
            TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &token)
            ? ERROR_SUCCESS : GetLastError();
        Check(status == ERROR_SUCCESS,
              "open process token for backup/restore privilege probe");
        if (status != ERROR_SUCCESS) break;

        backup_enabled = EnableTestPrivilege(
            token, L"SeBackupPrivilege", &previous_backup);
        Check(backup_enabled, "enable SeBackupPrivilege for backup/restore open");
        if (!backup_enabled) break;

        restore_enabled = EnableTestPrivilege(
            token, L"SeRestorePrivilege", &previous_restore);
        Check(restore_enabled, "enable SeRestorePrivilege for backup/restore open");
        if (!restore_enabled) break;

        DWORD token_bytes = 0;
        GetTokenInformation(token, TokenUser, nullptr, 0, &token_bytes);
        if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || token_bytes == 0) {
            Check(false, "query backup/restore current-user SID size");
            break;
        }
        std::vector<std::uint8_t> token_user_bytes(token_bytes);
        if (!GetTokenInformation(token, TokenUser, token_user_bytes.data(),
                                 token_bytes, &token_bytes)) {
            Check(false, "read backup/restore current-user SID");
            break;
        }
        auto* token_user = reinterpret_cast<TOKEN_USER*>(token_user_bytes.data());

        EXPLICIT_ACCESSW read_only{};
        read_only.grfAccessPermissions = READ_CONTROL | KEY_QUERY_VALUE;
        read_only.grfAccessMode = SET_ACCESS;
        read_only.grfInheritance = NO_INHERITANCE;
        read_only.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        read_only.Trustee.TrusteeType = TRUSTEE_IS_USER;
        read_only.Trustee.ptstrName = static_cast<LPWSTR>(token_user->User.Sid);
        DWORD acl_status = SetEntriesInAclW(1, &read_only, nullptr, &restricted_dacl);
        Check(acl_status == ERROR_SUCCESS,
              "build restrictive backup/restore fixture DACL");
        if (acl_status != ERROR_SUCCESS) break;

        const DWORD restricted_status = SetSecurityInfo(
            setup, SE_REGISTRY_KEY,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            nullptr, nullptr, restricted_dacl, nullptr);
        Check(restricted_status == ERROR_SUCCESS,
              "restrict fixture DACL before REG_OPTION_BACKUP_RESTORE open");
        if (restricted_status != ERROR_SUCCESS) break;
        Check(CaptureDescriptor(setup, &restricted_baseline),
              "capture restricted descriptor before backup/restore open");
        if (restricted_baseline.empty()) break;

        disposition = 0;
        status = RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr,
            REG_OPTION_BACKUP_RESTORE, 0, nullptr, &key, &disposition);
        std::printf(
            "DIAGNOSTIC: REG_OPTION_BACKUP_RESTORE open win32=%ld disposition=%lu options=0x%08lx\\n",
            status, static_cast<unsigned long>(disposition),
            static_cast<unsigned long>(REG_OPTION_BACKUP_RESTORE));
        Check(status == ERROR_SUCCESS,
              "open existing restricted key with REG_OPTION_BACKUP_RESTORE");
        if (status != ERROR_SUCCESS) break;
        Check(disposition == REG_OPENED_EXISTING_KEY,
              "REG_OPTION_BACKUP_RESTORE must open the existing fixture, never create it");
        if (disposition != REG_OPENED_EXISTING_KEY) break;

        std::vector<std::uint8_t> opened_descriptor;
        Check(CaptureDescriptor(key, &opened_descriptor) &&
                  opened_descriptor == restricted_baseline,
              "backup/restore handle can read the existing restricted descriptor");

        status = ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)
            ? ERROR_SUCCESS : GetLastError();
        Check(status == ERROR_SUCCESS,
              "resolve Administrators SID for backup/restore owner probe");
        if (status != ERROR_SUCCESS) break;

        DWORD security_status = SetSecurityInfo(
            key, SE_REGISTRY_KEY, OWNER_SECURITY_INFORMATION,
            administrators, nullptr, nullptr, nullptr);
        std::printf("DIAGNOSTIC: backup/restore owner change win32=%lu\\n",
                    static_cast<unsigned long>(security_status));
        Check(security_status == ERROR_ACCESS_DENIED,
              "SetSecurityInfo owner probe records the observed WRITE_OWNER denial");

        // Probe the Registry-specific security API separately. The privilege
        // override may be handled differently from SetSecurityInfo's access check.
        std::vector<std::uint8_t> alternate_owner_descriptor;
        Check(BuildOwnerOnlyDescriptor(administrators, &alternate_owner_descriptor),
              "build alternate owner-only security descriptor");
        if (alternate_owner_descriptor.empty()) break;

        status = RegSetKeySecurity(
            key, OWNER_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(alternate_owner_descriptor.data()));
        std::printf("DIAGNOSTIC: backup/restore RegSetKeySecurity owner change win32=%ld\\n",
                    status);
        Check(status == ERROR_SUCCESS,
              "REG_OPTION_BACKUP_RESTORE handle changes Owner through RegSetKeySecurity");
        if (status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> owner_changed_descriptor;
        PSID observed_owner = nullptr;
        BOOL owner_defaulted = FALSE;
        Check(CaptureDescriptor(key, &owner_changed_descriptor) &&
                  GetSecurityDescriptorOwner(
                      reinterpret_cast<PSECURITY_DESCRIPTOR>(owner_changed_descriptor.data()),
                      &observed_owner, &owner_defaulted) &&
                  observed_owner && EqualSid(observed_owner, administrators),
              "backup/restore handle applies the alternate Owner to the opened key");

        status = RegSetKeySecurity(
            key, OWNER_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(restricted_baseline.data()));
        Check(status == ERROR_SUCCESS,
              "backup/restore handle restores original Owner through RegSetKeySecurity");
        if (status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> alternate_group_descriptor;
        Check(BuildGroupOnlyDescriptor(administrators, &alternate_group_descriptor),
              "build alternate group-only security descriptor");
        if (alternate_group_descriptor.empty()) break;
        status = RegSetKeySecurity(
            key, GROUP_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(alternate_group_descriptor.data()));
        std::printf("DIAGNOSTIC: backup/restore RegSetKeySecurity group change win32=%ld\\n",
                    status);
        Check(status == ERROR_SUCCESS,
              "REG_OPTION_BACKUP_RESTORE handle changes Group through RegSetKeySecurity");
        if (status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> group_changed_descriptor;
        PSID observed_group = nullptr;
        BOOL group_defaulted = FALSE;
        Check(CaptureDescriptor(key, &group_changed_descriptor) &&
                  GetSecurityDescriptorGroup(
                      reinterpret_cast<PSECURITY_DESCRIPTOR>(group_changed_descriptor.data()),
                      &observed_group, &group_defaulted) &&
                  observed_group && EqualSid(observed_group, administrators),
              "backup/restore handle applies the alternate Group to the opened key");
        status = RegSetKeySecurity(
            key, GROUP_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(restricted_baseline.data()));
        Check(status == ERROR_SUCCESS,
              "backup/restore handle restores original Group through RegSetKeySecurity");
        if (status != ERROR_SUCCESS) break;

        EXPLICIT_ACCESSW write_access{};
        write_access.grfAccessPermissions =
            READ_CONTROL | KEY_QUERY_VALUE | KEY_SET_VALUE;
        write_access.grfAccessMode = SET_ACCESS;
        write_access.grfInheritance = NO_INHERITANCE;
        write_access.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        write_access.Trustee.TrusteeType = TRUSTEE_IS_USER;
        write_access.Trustee.ptstrName = static_cast<LPWSTR>(token_user->User.Sid);
        acl_status = SetEntriesInAclW(1, &write_access, nullptr, &temporary_dacl);
        Check(acl_status == ERROR_SUCCESS,
              "build temporary backup/restore write DACL");
        if (acl_status != ERROR_SUCCESS) break;

        security_status = SetSecurityInfo(
            key, SE_REGISTRY_KEY,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            nullptr, nullptr, temporary_dacl, nullptr);
        std::printf("DIAGNOSTIC: backup/restore DACL change win32=%lu\\n",
                    static_cast<unsigned long>(security_status));
        Check(security_status == ERROR_SUCCESS,
              "REG_OPTION_BACKUP_RESTORE handle can change the key DACL");
        if (security_status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> changed_descriptor;
        Check(CaptureDescriptor(key, &changed_descriptor) &&
                  changed_descriptor != restricted_baseline,
              "backup/restore handle applies the changed DACL to the opened key");

        constexpr wchar_t value_name[] = L"BackupRestoreSingleHandleWrite";
        constexpr wchar_t value_data[] = L"written-through-backup-restore-handle";
        status = RegSetValueExW(key, value_name, 0, REG_SZ,
            reinterpret_cast<const BYTE*>(value_data),
            static_cast<DWORD>(sizeof(value_data)));
        Check(status == ERROR_SUCCESS,
              "REG_OPTION_BACKUP_RESTORE handle can write a registry value");
        if (status != ERROR_SUCCESS) break;

        // Restore the restricted DACL through the same backup/restore handle.
        // Owner and Group remain unchanged in this subtest; the retained setup
        // handle is used only afterward to restore the fixture's original state.
        status = RegSetKeySecurity(
            key,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(restricted_baseline.data()));
        Check(status == ERROR_SUCCESS,
              "backup/restore handle restores the restricted DACL through the same handle");
        if (status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> same_handle_restored;
        Check(CaptureDescriptor(key, &same_handle_restored) &&
                  DescriptorsEquivalent(same_handle_restored, restricted_baseline),
              "same-handle DACL restoration matches the restricted descriptor semantically");

        status = RegSetKeySecurity(
            key,
            OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(baseline.data()));
        Check(status == ERROR_SUCCESS,
              "backup/restore handle restores original Owner, Group and DACL through the same handle");
        if (status != ERROR_SUCCESS) break;

        std::vector<std::uint8_t> restored;
        Check(CaptureDescriptor(key, &restored) &&
                  DescriptorsEquivalent(restored, baseline),
              "same backup/restore handle restores original security descriptor semantically");
        if (!DescriptorsEquivalent(restored, baseline)) break;
        baseline_restored = true;

        status = RegDeleteKeyW(HKEY_CURRENT_USER, path.c_str());
        Check(status == ERROR_SUCCESS,
              "delete original fixture while backup/restore handle remains open");
        if (status != ERROR_SUCCESS) break;

        disposition = 0;
        status = RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0,
            KEY_ALL_ACCESS, nullptr, &replacement, &disposition);
        Check(status == ERROR_SUCCESS,
              "create same-path replacement while backup/restore handle remains open");
        if (status != ERROR_SUCCESS) break;

        security_status = SetSecurityInfo(
            replacement, SE_REGISTRY_KEY, OWNER_SECURITY_INFORMATION,
            administrators, nullptr, nullptr, nullptr);
        Check(security_status == ERROR_SUCCESS,
              "give same-path replacement a distinguishable owner");
        if (security_status != ERROR_SUCCESS) break;

        Check(CaptureDescriptor(replacement, &replacement_before),
              "capture replacement descriptor before old-handle operations");
        if (replacement_before.empty()) break;

        constexpr wchar_t late_name[] = L"MustNotReachBackupRestoreReplacement";
        constexpr DWORD late_value = 0x4D425247;
        const LONG old_handle_write = RegSetValueExW(
            key, late_name, 0, REG_DWORD,
            reinterpret_cast<const BYTE*>(&late_value), sizeof(late_value));
        Check(old_handle_write == ERROR_SUCCESS ||
                  old_handle_write == ERROR_KEY_DELETED ||
                  old_handle_write == ERROR_FILE_NOT_FOUND,
              "old backup/restore handle write stays on the original object or fails");

        const LONG old_handle_restore = RegSetKeySecurity(
            key, OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
                DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(baseline.data()));
        Check(old_handle_restore == ERROR_SUCCESS ||
                  old_handle_restore == ERROR_KEY_DELETED ||
                  old_handle_restore == ERROR_FILE_NOT_FOUND,
              "old backup/restore handle restore stays on the original object or fails");

        std::vector<std::uint8_t> replacement_after;
        Check(CaptureDescriptor(replacement, &replacement_after) &&
                  replacement_after == replacement_before,
              "old backup/restore handle cannot change replacement security descriptor");

        DWORD observed_type = 0;
        DWORD observed_bytes = sizeof(DWORD);
        DWORD observed_value = 0;
        const LONG replacement_probe = RegQueryValueExW(
            replacement, late_name, nullptr, &observed_type,
            reinterpret_cast<BYTE*>(&observed_value), &observed_bytes);
        Check(replacement_probe == ERROR_FILE_NOT_FOUND,
              "old backup/restore handle cannot write into same-path replacement");
    } while (false);

    // Restore through the retained setup handle before cleanup if any earlier
    // assertion interrupted the probe after the fixture DACL was restricted.
    if (setup && !baseline.empty() && !baseline_restored) {
        const LONG recovery_status = RegSetKeySecurity(
            setup, OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION |
                DACL_SECURITY_INFORMATION,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(baseline.data()));
        if (recovery_status != ERROR_SUCCESS) {
            std::printf("DIAGNOSTIC: backup/restore fixture recovery win32=%ld\\n",
                        recovery_status);
            Check(false, "restore backup/restore fixture through retained setup handle");
        }
    }
    if (replacement) RegCloseKey(replacement);
    if (key) RegCloseKey(key);
    if (setup) RegCloseKey(setup);
    if (path_created) {
        const LONG cleanup = RegDeleteKeyW(HKEY_CURRENT_USER, path.c_str());
        if (cleanup != ERROR_SUCCESS && cleanup != ERROR_FILE_NOT_FOUND &&
            cleanup != ERROR_PATH_NOT_FOUND) {
            std::printf("DIAGNOSTIC: backup/restore fixture cleanup win32=%ld\\n",
                        cleanup);
            Check(false, "remove backup/restore fixture leaf key");
        }
    }
    if (temporary_dacl) LocalFree(temporary_dacl);
    if (restricted_dacl) LocalFree(restricted_dacl);
    if (administrators) LocalFree(administrators);
    if (token) {
        if (restore_enabled)
            AdjustTokenPrivileges(token, FALSE, &previous_restore, 0, nullptr, nullptr);
        if (backup_enabled)
            AdjustTokenPrivileges(token, FALSE, &previous_backup, 0, nullptr, nullptr);
        CloseHandle(token);
    }
}

void TestExistingFxPropertiesRestoresIndependentDescriptor() {
    using micbridge::platform::windows::RegistrySecurityOverride;
    constexpr wchar_t path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverrideExistingFx";
    HKEY parent = nullptr;
    HKEY fx = nullptr;
    HKEY nested = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &parent, &disposition);
    Check(status == ERROR_SUCCESS, "create existing-Fx parent fixture");
    if (status != ERROR_SUCCESS) return;

    status = RegCreateKeyExW(parent, L"FxProperties", 0, nullptr, 0,
        KEY_ALL_ACCESS, nullptr, &fx, &disposition);
    Check(status == ERROR_SUCCESS, "create pre-existing FxProperties fixture");
    if (status == ERROR_SUCCESS) {
        status = RegCreateKeyExW(fx, L"Nested", 0, nullptr, 0,
            KEY_ALL_ACCESS, nullptr, &nested, &disposition);
    }
    Check(status == ERROR_SUCCESS, "create descendant beneath pre-existing FxProperties");
    if (status != ERROR_SUCCESS) {
        if (nested) RegCloseKey(nested);
        if (fx) RegCloseKey(fx);
        RegCloseKey(parent);
        RegDeleteTreeW(HKEY_CURRENT_USER, path);
        RegDeleteKeyW(HKEY_CURRENT_USER, path);
        return;
    }

    std::vector<std::uint8_t> parent_baseline;
    std::vector<std::uint8_t> fx_baseline;
    Check(CaptureDescriptor(parent, &parent_baseline),
          "capture immutable endpoint-parent descriptor");
    Check(CaptureDescriptor(fx, &fx_baseline),
          "capture independent immutable FxProperties descriptor");

    if (!parent_baseline.empty() && !fx_baseline.empty()) {
        RegistrySecurityOverride parent_override(HKEY_CURRENT_USER, path, true);
        Check(parent_override.active(),
              "parent inheritable temporary override activates");
        if (parent_override.active()) {
            Check(HasAdministratorsTemporaryRights(fx),
                  "pre-existing FxProperties receives inherited temporary ACE");
            Check(HasAdministratorsTemporaryRights(nested),
                  "FxProperties descendant receives inherited temporary ACE");

            RegistrySecurityOverride fx_override(
                HKEY_CURRENT_USER, std::wstring(path) + L"\\FxProperties", false);
            Check(fx_override.active(),
                  "existing FxProperties gets a separate non-inheriting override");
            if (fx_override.active()) {
                Check(parent_override.RestoreToWithInheritance(parent_baseline),
                      "restore parent baseline and propagate inherited ACE removal");
                Check(!HasAdministratorsTemporaryRights(fx),
                      "parent restore removes inherited temporary ACE from FxProperties");
                Check(!HasAdministratorsTemporaryRights(nested),
                      "parent restore removes inherited temporary ACE from nested descendant");
                Check(fx_override.RestoreTo(fx_baseline),
                      "restore FxProperties from its own immutable descriptor");
                std::vector<std::uint8_t> fx_restored;
                Check(CaptureDescriptor(fx, &fx_restored) &&
                          !fx_restored.empty() && fx_restored == fx_baseline,
                      "FxProperties Owner/Group/DACL match its independent baseline");
                Check(!fx_override.active(),
                      "independent FxProperties restore clears its active state");
            }
        }
    }

    RegCloseKey(nested);
    RegCloseKey(fx);
    RegCloseKey(parent);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    RegDeleteKeyW(HKEY_CURRENT_USER, path);
}

void TestProtectedParentKeepsDaclProtection() {
    using micbridge::platform::windows::RegistrySecurityOverride;
    constexpr wchar_t path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverrideProtectedParent";
    HKEY parent = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &parent, &disposition);
    Check(status == ERROR_SUCCESS, "create protected-parent fixture");
    if (status != ERROR_SUCCESS) return;

    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    DWORD security_status = GetSecurityInfo(parent, SE_REGISTRY_KEY,
        DACL_SECURITY_INFORMATION, nullptr, nullptr, &dacl, nullptr, &descriptor);
    Check(security_status == ERROR_SUCCESS,
          "read DACL before protecting parent fixture");
    if (security_status == ERROR_SUCCESS) {
        security_status = SetSecurityInfo(parent, SE_REGISTRY_KEY,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            nullptr, nullptr, dacl, nullptr);
    }
    if (descriptor) LocalFree(descriptor);
    Check(security_status == ERROR_SUCCESS,
          "set original parent DACL protection state");

    std::vector<std::uint8_t> baseline;
    Check(CaptureDescriptor(parent, &baseline) && IsDaclProtected(parent),
          "capture protected parent baseline");
    if (!baseline.empty() && IsDaclProtected(parent)) {
        HKEY child = nullptr;
        {
            RegistrySecurityOverride override(HKEY_CURRENT_USER, path, true);
            Check(override.active(), "protected parent temporary override activates");
            if (override.active()) {
                Check(IsDaclProtected(parent),
                      "temporary grant preserves parent's protected DACL state");
                Check(RegCreateKeyExW(parent, L"FxProperties", 0, nullptr, 0,
                    KEY_ALL_ACCESS, nullptr, &child, &disposition) == ERROR_SUCCESS,
                    "create child beneath protected parent temporary grant");
                if (child) Check(HasAdministratorsTemporaryRights(child),
                    "child inherits temporary ACE from protected parent");
                Check(override.RestoreToWithInheritance(baseline),
                      "restore protected parent baseline with inheritance propagation");
                Check(IsDaclProtected(parent),
                      "restored parent remains DACL-protected");
                if (child) Check(!HasAdministratorsTemporaryRights(child),
                    "child loses temporary ACE after protected parent restore");
            }
        }
        if (child) RegCloseKey(child);
    }

    RegCloseKey(parent);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    RegDeleteKeyW(HKEY_CURRENT_USER, path);
}

bool RunAdjustTokenPrivilegesVariant(HANDLE source_token, bool legacy_form,
                                     const wchar_t* privilege_name,
                                     BOOL* returned_true, DWORD* immediate_error,
                                     DWORD* previous_length, DWORD* setup_error) {
    if (!returned_true || !immediate_error || !previous_length || !setup_error)
        return false;
    *returned_true = FALSE;
    *immediate_error = ERROR_SUCCESS;
    *previous_length = 0;
    *setup_error = ERROR_SUCCESS;

    HANDLE isolated_token = nullptr;
    if (!DuplicateTokenEx(source_token,
            TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES,
            nullptr, SecurityImpersonation, TokenImpersonation,
            &isolated_token)) {
        *setup_error = GetLastError();
        return false;
    }

    LUID luid{};
    if (!LookupPrivilegeValueW(nullptr, privilege_name, &luid)) {
        *setup_error = GetLastError();
        CloseHandle(isolated_token);
        return false;
    }

    TOKEN_PRIVILEGES requested{};
    requested.PrivilegeCount = 1;
    requested.Privileges[0].Luid = luid;
    requested.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;

    TOKEN_PRIVILEGES previous{};
    SetLastError(ERROR_SUCCESS);
    if (legacy_form) {
        *returned_true = AdjustTokenPrivileges(
            isolated_token, FALSE, &requested, 0, nullptr, nullptr);
    } else {
        *returned_true = AdjustTokenPrivileges(
            isolated_token, FALSE, &requested,
            sizeof(previous), &previous, previous_length);
    }
    *immediate_error = GetLastError();

    // Each variant owns a separate duplicated token. Closing it discards any
    // privilege-state change without modifying the process token.
    CloseHandle(isolated_token);
    return true;
}

void DiagnoseAdjustTokenPrivilegesCallForms() {
    HANDLE source_token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY,
                          &source_token)) {
        std::printf("DIAGNOSTIC: OpenProcessToken for comparison failed=%lu\\n",
                    static_cast<unsigned long>(GetLastError()));
        return;
    }

    BOOL current_result = FALSE;
    DWORD current_error = ERROR_SUCCESS;
    DWORD current_previous_length = 0;
    DWORD current_setup_error = ERROR_SUCCESS;
    const bool current_ran = RunAdjustTokenPrivilegesVariant(
        source_token, false, L"SeTakeOwnershipPrivilege",
        &current_result, &current_error, &current_previous_length,
        &current_setup_error);

    BOOL legacy_result = FALSE;
    DWORD legacy_error = ERROR_SUCCESS;
    DWORD legacy_previous_length = 0;
    DWORD legacy_setup_error = ERROR_SUCCESS;
    const bool legacy_ran = RunAdjustTokenPrivilegesVariant(
        source_token, true, L"SeTakeOwnershipPrivilege",
        &legacy_result, &legacy_error, &legacy_previous_length,
        &legacy_setup_error);

    CloseHandle(source_token);

    std::printf("DIAGNOSTIC: current-form ran=%u returned TRUE=%u immediate GetLastError=%lu PreviousState bytes=%lu setup_error=%lu\\n",
        current_ran ? 1u : 0u, current_result ? 1u : 0u,
        static_cast<unsigned long>(current_error),
        static_cast<unsigned long>(current_previous_length),
        static_cast<unsigned long>(current_setup_error));
    std::printf("DIAGNOSTIC: legacy-form ran=%u returned TRUE=%u immediate GetLastError=%lu PreviousState bytes=%lu setup_error=%lu\\n",
        legacy_ran ? 1u : 0u, legacy_result ? 1u : 0u,
        static_cast<unsigned long>(legacy_error),
        static_cast<unsigned long>(legacy_previous_length),
        static_cast<unsigned long>(legacy_setup_error));
}

void TestInheritancePropagationAndFailClosedPreflight() {
    using micbridge::platform::windows::RegistrySecurityOverride;
    constexpr wchar_t propagation_path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverridePropagation";
    HKEY parent = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(HKEY_CURRENT_USER, propagation_path, 0,
        nullptr, 0, KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &parent, &disposition);
    Check(status == ERROR_SUCCESS, "create inheritance propagation parent");
    if (status == ERROR_SUCCESS) {
        std::vector<std::uint8_t> original;
        Check(CaptureDescriptor(parent, &original),
              "capture propagation parent baseline");
        HKEY fx = nullptr, unrelated = nullptr, nested = nullptr;
        {
            RegistrySecurityOverride override(
                HKEY_CURRENT_USER, propagation_path, true);
            Check(override.active(), "parent inheritable override becomes active");
            if (override.active()) {
                DWORD child_disposition = 0;
                Check(RegCreateKeyExW(parent, L"FxProperties", 0, nullptr, 0,
                    KEY_ALL_ACCESS, nullptr, &fx, &child_disposition) == ERROR_SUCCESS,
                    "create FxProperties beneath temporary parent grant");
                Check(RegCreateKeyExW(parent, L"Unrelated", 0, nullptr, 0,
                    KEY_ALL_ACCESS, nullptr, &unrelated, &child_disposition) == ERROR_SUCCESS,
                    "create unrelated descendant beneath temporary parent grant");
                if (unrelated) {
                    Check(RegCreateKeyExW(unrelated, L"Nested", 0, nullptr, 0,
                        KEY_ALL_ACCESS, nullptr, &nested, &child_disposition) == ERROR_SUCCESS,
                        "create nested unrelated descendant");
                }
                if (fx) Check(HasAdministratorsTemporaryRights(fx),
                    "FxProperties inherits the temporary limited ACE");
                if (unrelated) Check(HasAdministratorsTemporaryRights(unrelated),
                    "unrelated child inherits the temporary limited ACE");
                if (nested) Check(HasAdministratorsTemporaryRights(nested),
                    "nested unrelated descendant inherits the temporary limited ACE");

                Check(override.RestoreToWithInheritance(original),
                      "parent restore propagates removal of temporary ACEs");
                Check(!override.active(),
                      "successful inheritance restore clears active state");
                if (fx) Check(!HasAdministratorsTemporaryRights(fx),
                    "FxProperties no longer has the temporary inherited ACE");
                if (unrelated) Check(!HasAdministratorsTemporaryRights(unrelated),
                    "unrelated child no longer has the temporary inherited ACE");
                if (nested) Check(!HasAdministratorsTemporaryRights(nested),
                    "nested unrelated descendant no longer has the temporary inherited ACE");
                std::vector<std::uint8_t> restored;
                Check(CaptureDescriptor(parent, &restored) &&
                          !original.empty() && original == restored,
                      "parent Owner/Group/DACL return to the captured baseline");
            }
        }
        if (nested) RegCloseKey(nested);
        if (unrelated) RegCloseKey(unrelated);
        if (fx) RegCloseKey(fx);
        RegCloseKey(parent);
        RegDeleteTreeW(HKEY_CURRENT_USER, propagation_path);
        RegDeleteKeyW(HKEY_CURRENT_USER, propagation_path);
    }

    constexpr wchar_t null_parent_path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverrideNullChild";
    HKEY null_parent = nullptr, null_child = nullptr;
    status = RegCreateKeyExW(HKEY_CURRENT_USER, null_parent_path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &null_parent, &disposition);
    Check(status == ERROR_SUCCESS, "create null-DACL preflight parent");
    if (status == ERROR_SUCCESS) {
        DWORD child_disposition = 0;
        status = RegCreateKeyExW(null_parent, L"Child", 0, nullptr, 0,
            KEY_ALL_ACCESS, nullptr, &null_child, &child_disposition);
        Check(status == ERROR_SUCCESS, "create null-DACL preflight child");
        if (status == ERROR_SUCCESS) {
            Check(SetSecurityInfo(null_child, SE_REGISTRY_KEY,
                DACL_SECURITY_INFORMATION, nullptr, nullptr, nullptr, nullptr) ==
                    ERROR_SUCCESS,
                "set descendant NULL DACL fixture");
            std::vector<std::uint8_t> parent_before, parent_after;
            Check(CaptureDescriptor(null_parent, &parent_before),
                  "capture parent before rejected preflight");
            {
                RegistrySecurityOverride rejected(
                    HKEY_CURRENT_USER, null_parent_path, true);
                Check(!rejected.active(),
                      "inheritable override rejects a descendant NULL DACL");
            }
            Check(CaptureDescriptor(null_parent, &parent_after) &&
                      !parent_before.empty() && parent_before == parent_after,
                  "failed preflight leaves parent Registry descriptor unchanged");

            RegistrySecurityOverride non_inheriting(
                HKEY_CURRENT_USER, null_parent_path, false);
            Check(non_inheriting.active(),
                  "non-inheriting override skips unrelated subtree propagation preflight");
            if (non_inheriting.active())
                Check(non_inheriting.Restore(),
                      "non-inheriting override restores its exact descriptor");
        }
        if (null_child) RegCloseKey(null_child);
        RegCloseKey(null_parent);
        RegDeleteTreeW(HKEY_CURRENT_USER, null_parent_path);
        RegDeleteKeyW(HKEY_CURRENT_USER, null_parent_path);
    }

    constexpr wchar_t retry_parent_path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverridePropagationRetry";
    HKEY retry_parent = nullptr, retry_child = nullptr;
    status = RegCreateKeyExW(HKEY_CURRENT_USER, retry_parent_path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &retry_parent, &disposition);
    Check(status == ERROR_SUCCESS, "create propagation retry parent");
    if (status == ERROR_SUCCESS) {
        std::vector<std::uint8_t> original;
        Check(CaptureDescriptor(retry_parent, &original),
              "capture propagation retry baseline");
        RegistrySecurityOverride retry(
            HKEY_CURRENT_USER, retry_parent_path, true);
        Check(retry.active(), "propagation retry override becomes active");
        if (retry.active()) {
            DWORD child_disposition = 0;
            status = RegCreateKeyExW(retry_parent, L"Child", 0, nullptr, 0,
                KEY_ALL_ACCESS, nullptr, &retry_child, &child_disposition);
            Check(status == ERROR_SUCCESS, "create descendant after initial preflight");
            std::vector<std::uint8_t> child_before_null;
            if (retry_child) {
                Check(CaptureDescriptor(retry_child, &child_before_null),
                      "capture child descriptor before NULL-DACL fault injection");
                Check(SetSecurityInfo(retry_child, SE_REGISTRY_KEY,
                    DACL_SECURITY_INFORMATION, nullptr, nullptr, nullptr, nullptr) ==
                        ERROR_SUCCESS,
                    "inject descendant NULL DACL before parent restoration");
                Check(!retry.RestoreToWithInheritance(original),
                      "restore preflight rejects a newly introduced NULL DACL");
                Check(retry.active(),
                      "failed inheritance restore retains retry state");
                if (!child_before_null.empty()) {
                    Check(RegSetKeySecurity(retry_child, DACL_SECURITY_INFORMATION,
                        reinterpret_cast<PSECURITY_DESCRIPTOR>(
                            child_before_null.data())) == ERROR_SUCCESS,
                        "restore child DACL fixture before retry");
                }
                Check(retry.RestoreToWithInheritance(original),
                      "inheritance restore succeeds after descendant DACL is repaired");
                Check(!retry.active(),
                      "successful inheritance retry clears active state");
                Check(!HasAdministratorsTemporaryRights(retry_child),
                      "retry removes the inherited temporary ACE from the child");
            }
        }
        if (retry_child) RegCloseKey(retry_child);
        RegCloseKey(retry_parent);
        RegDeleteTreeW(HKEY_CURRENT_USER, retry_parent_path);
        RegDeleteKeyW(HKEY_CURRENT_USER, retry_parent_path);
    }
}


#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
void TestPartialFxOverrideFailureRetainsDescriptorRestoreHandle() {
    using micbridge::platform::windows::RegistrySecurityOverride;
    constexpr wchar_t path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverridePartialFxRestore";
    HKEY key = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(
        HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &key, &disposition);
    Check(status == ERROR_SUCCESS,
          "create partial Fx override rollback fixture");
    if (status != ERROR_SUCCESS) return;

    std::vector<std::uint8_t> baseline;
    Check(CaptureDescriptor(key, &baseline),
          "capture immutable Fx descriptor before partial override");
    RegCloseKey(key);
    if (baseline.empty()) {
        RegDeleteTreeW(HKEY_CURRENT_USER, path);
        RegDeleteKeyW(HKEY_CURRENT_USER, path);
        return;
    }

    RegistrySecurityOverride::SetRestoreFailureInjectionForTesting(true, true);
    bool pending = false;
    {
        RegistrySecurityOverride override(HKEY_CURRENT_USER, path, false);
        Check(!override.active(),
              "injected partial Owner mutation must not report active override");
        pending = override.restore_pending();
        Check(pending,
              "partial Owner mutation with failed first rollback retains restore-pending state");
        Check(override.failure_stage() == 34 || override.error() == ERROR_ACCESS_DENIED,
              "partial override failure preserves its diagnostic failure state");
        if (pending) {
            Check(override.RestoreTo(baseline),
                  "retry applies and verifies immutable Fx descriptor on retained handle");
            Check(!override.restore_pending(),
                  "successful baseline restore clears pending rollback state");
        }
    }
    RegistrySecurityOverride::SetRestoreFailureInjectionForTesting(false, false);

    key = nullptr;
    status = RegOpenKeyExW(HKEY_CURRENT_USER, path, 0,
        KEY_READ | READ_CONTROL, &key);
    Check(status == ERROR_SUCCESS,
          "partial override fixture remains openable after recovery retry");
    if (status == ERROR_SUCCESS) {
        std::vector<std::uint8_t> restored;
        Check(CaptureDescriptor(key, &restored) && restored == baseline,
              "recovered Fx descriptor exactly matches immutable baseline");
        RegCloseKey(key);
    }
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    RegDeleteKeyW(HKEY_CURRENT_USER, path);
}

int g_adjust_call_count = 0;
BOOL WINAPI FailOneReportedPrivilegeRestore(
    HANDLE token, BOOL disable_all, PTOKEN_PRIVILEGES new_state,
    DWORD buffer_length, PTOKEN_PRIVILEGES previous_state,
    PDWORD return_length) {
    ++g_adjust_call_count;
    const BOOL actual = ::AdjustTokenPrivileges(
        token, disable_all, new_state, buffer_length,
        previous_state, return_length);
    if (g_adjust_call_count == 3) {
        SetLastError(ERROR_ACCESS_DENIED);
        return FALSE;
    }
    return actual;
}

void TestFinalPrivilegeRestoreFailureIsReportedAndClosed() {
    using micbridge::platform::windows::RegistrySecurityOverride;
    constexpr wchar_t path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverrideFinalPrivilegeFailure";
    HKEY key = nullptr;
    DWORD disposition = 0;
    const LONG status = RegCreateKeyExW(
        HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_ALL_ACCESS | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &key, &disposition);
    Check(status == ERROR_SUCCESS,
          "create final privilege restoration failure fixture");
    if (status != ERROR_SUCCESS) return;
    RegCloseKey(key);

    g_adjust_call_count = 0;
    RegistrySecurityOverride::SetAdjustTokenPrivilegesForTesting(
        &FailOneReportedPrivilegeRestore);
    {
        RegistrySecurityOverride override(HKEY_CURRENT_USER, path, false);
        Check(override.active(),
              "override activates with deterministic privilege API hook");
    }
    RegistrySecurityOverride::SetAdjustTokenPrivilegesForTesting(nullptr);
    Check(g_adjust_call_count == 4,
          "destructor attempts both privilege restorations after one reported failure");

    wchar_t program_data[32768] = {};
    const DWORD program_data_length = GetEnvironmentVariableW(
        L"ProgramData", program_data, static_cast<DWORD>(_countof(program_data)));
    if (program_data_length > 0 && program_data_length < _countof(program_data)) {
        const std::wstring log_path = std::wstring(program_data, program_data_length) +
            L"\\MicBridgeAPO\\Logs\\MicBridge-Backend.log";
        std::ifstream log(std::filesystem::path(log_path), std::ios::binary);
        const std::string contents((std::istreambuf_iterator<char>(log)),
                                   std::istreambuf_iterator<char>());
        Check(contents.find("component=\"RegistrySecurityOverride\"") != std::string::npos,
              "final privilege failure writes RegistrySecurityOverride diagnostic");
        Check(contents.find("outcome=\"FATAL\"") != std::string::npos,
              "final privilege failure is recorded with FATAL outcome");
        Check(contents.find("Final process-token privilege restoration failed") != std::string::npos,
              "final privilege failure detail is persisted");
    } else {
        Check(false, "ProgramData path is available for fatal diagnostic verification");
    }
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, path, 0, KEY_READ, &key) == ERROR_SUCCESS,
          "registry fixture remains accessible after final privilege failure");
    if (key) RegCloseKey(key);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    RegDeleteKeyW(HKEY_CURRENT_USER, path);
}
#endif

}

int main() {
    constexpr wchar_t path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverride";
    HKEY key = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, nullptr, 0,
        KEY_READ | KEY_WRITE | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &key, &disposition);
    if (status != ERROR_SUCCESS) {
        std::printf("FAIL: fixture create failed: %ld\n", status);
        return 1;
    }

    std::vector<std::uint8_t> original;
    Check(CaptureDescriptor(key, &original), "capture original fixture descriptor");
    {
        micbridge::platform::windows::RegistrySecurityOverride override(
            HKEY_CURRENT_USER, path);
        if (!override.active()) {
            std::printf("DIAGNOSTIC: temporary override inactive, Win32 error=%lu\\n",
                        static_cast<unsigned long>(override.error()));
            std::printf("DIAGNOSTIC: failure stage=%lu\\n",
                        static_cast<unsigned long>(override.failure_stage()));
            if (override.failure_stage() == 112) {
                std::printf("DIAGNOSTIC: production-form AdjustTokenPrivileges returned TRUE=%u; immediate GetLastError=%lu\\n",
                    override.adjust_returned_true() ? 1u : 0u,
                    static_cast<unsigned long>(override.adjust_last_error()));
                DiagnoseAdjustTokenPrivilegesCallForms();
            }
        }
        Check(override.active(), "temporary override should become active");
        if (override.active()) {
            Check(HasAdministratorsTemporaryRights(key),
                  "Administrators should receive only inherited create-subkey and set-value rights");
            Check(override.Restore(), "explicit restore should succeed");
            Check(!override.active(), "override should be inactive after restore");
        }
    }

    std::vector<std::uint8_t> restored;
    Check(CaptureDescriptor(key, &restored), "capture restored fixture descriptor");
    Check(!original.empty() && original == restored,
          "restored Owner/Group/DACL descriptor must exactly match original bytes");

    // A fresh override must be able to apply the immutable baseline descriptor
    // even when the descriptor captured at construction is already temporary.
    {
        micbridge::platform::windows::RegistrySecurityOverride override(
            HKEY_CURRENT_USER, path);
        Check(override.active(), "second temporary override should become active");
        if (override.active()) {
            Check(override.RestoreTo(original),
                  "durable baseline descriptor should be applied explicitly");
            Check(!override.active(),
                  "RestoreTo should mark the temporary override complete");
        }
    }

    std::vector<std::uint8_t> restored_after_durable_apply;
    Check(CaptureDescriptor(key, &restored_after_durable_apply),
          "capture descriptor after durable baseline apply");
    Check(!original.empty() && original == restored_after_durable_apply,
          "destructor must not replace the durable baseline descriptor");

    // Invalid, empty, oversized and non-self-relative descriptors must fail
    // closed without changing the temporary ACL. The original snapshot must
    // remain usable for a normal rollback after each rejected input.
    {
        micbridge::platform::windows::RegistrySecurityOverride override(
            HKEY_CURRENT_USER, path);
        Check(override.active(), "third temporary override should become active");
        if (override.active()) {
            std::vector<std::uint8_t> temporary_before;
            Check(CaptureDescriptor(key, &temporary_before),
                  "capture temporary descriptor before invalid restore attempts");

            const std::vector<std::uint8_t> invalid_descriptor{0x01, 0x02, 0x03};
            Check(!override.RestoreTo(invalid_descriptor),
                  "malformed durable descriptor must be rejected");

            const std::vector<std::uint8_t> empty_descriptor;
            Check(!override.RestoreTo(empty_descriptor),
                  "empty durable descriptor must be rejected");

            const std::vector<std::uint8_t> oversized_descriptor(64 * 1024 + 1, 0);
            Check(!override.RestoreTo(oversized_descriptor),
                  "oversized durable descriptor must be rejected");

            SECURITY_DESCRIPTOR absolute_descriptor{};
            Check(InitializeSecurityDescriptor(&absolute_descriptor,
                      SECURITY_DESCRIPTOR_REVISION) != FALSE,
                  "initialize absolute descriptor fixture");
            const auto* absolute_bytes =
                reinterpret_cast<const std::uint8_t*>(&absolute_descriptor);
            const std::vector<std::uint8_t> non_relative_descriptor(
                absolute_bytes, absolute_bytes + sizeof(absolute_descriptor));
            Check(!override.RestoreTo(non_relative_descriptor),
                  "non-self-relative descriptor must be rejected");

            Check(override.active(),
                  "rejected RestoreTo attempts must leave temporary override active");
            std::vector<std::uint8_t> temporary_after;
            Check(CaptureDescriptor(key, &temporary_after),
                  "capture temporary descriptor after invalid restore attempts");
            Check(!temporary_before.empty() &&
                      temporary_before == temporary_after,
                  "rejected RestoreTo attempts must not mutate the registry ACL");

            Check(override.Restore(),
                  "failed RestoreTo attempts must still permit restoring captured state");
        }
    }

    // A deleted target's retained handle must never retarget a replacement
    // created at the same path. This is a fail-closed identity guarantee.
    constexpr wchar_t retry_path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverrideRetry";
    HKEY retry_key = nullptr;
    DWORD retry_disposition = 0;
    status = RegCreateKeyExW(HKEY_CURRENT_USER, retry_path, 0, nullptr, 0,
        KEY_READ | KEY_WRITE | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &retry_key, &retry_disposition);
    Check(status == ERROR_SUCCESS, "create restore identity fixture");
    if (status == ERROR_SUCCESS) {
        std::vector<std::uint8_t> retry_original;
        Check(CaptureDescriptor(retry_key, &retry_original),
              "capture original target descriptor");
        RegCloseKey(retry_key);

        micbridge::platform::windows::RegistrySecurityOverride retry_override(
            HKEY_CURRENT_USER, retry_path);
        Check(retry_override.active(),
              "restore identity override should become active");
        if (retry_override.active()) {
            status = RegDeleteKeyW(HKEY_CURRENT_USER, retry_path);
            Check(status == ERROR_SUCCESS,
                  "delete original target while retained handle remains open");
            if (status == ERROR_SUCCESS) {
                Check(!retry_override.RestoreTo(retry_original),
                      "RestoreTo must fail on deleted original handle");
                Check(retry_override.active(),
                      "failed restore must retain recovery state");

                retry_key = nullptr;
                status = RegCreateKeyExW(HKEY_CURRENT_USER, retry_path, 0,
                    nullptr, 0,
                    KEY_READ | KEY_WRITE | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
                    nullptr, &retry_key, &retry_disposition);
                Check(status == ERROR_SUCCESS,
                      "create same-path replacement after original deletion");
                if (status == ERROR_SUCCESS) {
                    std::vector<std::uint8_t> replacement_before;
                    Check(CaptureDescriptor(retry_key, &replacement_before),
                          "capture replacement descriptor before old-handle restore");
                    Check(!replacement_before.empty(),
                          "replacement descriptor must be available");
                    Check(!retry_override.RestoreTo(retry_original),
                          "old handle must not restore into same-path replacement");
                    std::vector<std::uint8_t> replacement_after;
                    Check(CaptureDescriptor(retry_key, &replacement_after),
                          "capture replacement descriptor after old-handle restore");
                    Check(!replacement_before.empty() &&
                              replacement_before == replacement_after,
                          "old-handle restore must leave replacement descriptor unchanged");
                    Check(retry_override.active(),
                          "failed old-handle restore must retain active recovery state");
                    RegCloseKey(retry_key);
                }
            }
        }
    }
    RegDeleteTreeW(HKEY_CURRENT_USER, retry_path);
    RegDeleteKeyW(HKEY_CURRENT_USER, retry_path);

    TestOpenRegistryHandleIsolatedFromPathReplacement();
    TestSingleHandlePrivilegeAccessAndReplacement();
    TestBackupRestoreOptionSingleHandle();
    TestInheritancePropagationAndFailClosedPreflight();
    TestExistingFxPropertiesRestoresIndependentDescriptor();
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    TestPartialFxOverrideFailureRetainsDescriptorRestoreHandle();
#endif
    TestProtectedParentKeepsDaclProtection();
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    TestFinalPrivilegeRestoreFailureIsReportedAndClosed();
#endif

    RegCloseKey(key);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    std::printf("registry_security_override_tests: %s (%d failures)\n",
        failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
