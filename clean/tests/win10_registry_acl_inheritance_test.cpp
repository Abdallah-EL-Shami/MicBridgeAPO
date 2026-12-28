#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#include <winternl.h>

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {
constexpr DWORD kTemporaryRights = KEY_CREATE_SUB_KEY | KEY_SET_VALUE;
constexpr SECURITY_INFORMATION kDaclInformation =
    DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION;

void Report(bool condition, const char* message, int* failures) {
    std::printf("%s: %s\n", condition ? "PASS" : "FAIL", message);
    if (!condition) ++*failures;
}

bool IsWindows10Build19045() {
    using RtlGetVersionFn = LONG(WINAPI*)(PRTL_OSVERSIONINFOW);
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    auto get_version = ntdll ? reinterpret_cast<RtlGetVersionFn>(
        GetProcAddress(ntdll, "RtlGetVersion")) : nullptr;
    if (!get_version) return false;
    RTL_OSVERSIONINFOW version{};
    version.dwOSVersionInfoSize = sizeof(version);
    return get_version(&version) == 0 && version.dwMajorVersion == 10 &&
           version.dwMinorVersion == 0 && version.dwBuildNumber == 19045;
}

bool GetCurrentUserSidString(std::wstring* sid_text) {
    if (!sid_text) return false;
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    DWORD bytes = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &bytes);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || bytes == 0) {
        CloseHandle(token);
        return false;
    }
    std::vector<BYTE> buffer(bytes);
    const BOOL queried = GetTokenInformation(
        token, TokenUser, buffer.data(), bytes, &bytes);
    CloseHandle(token);
    if (!queried) return false;
    auto* user = reinterpret_cast<TOKEN_USER*>(buffer.data());
    LPWSTR text = nullptr;
    if (!ConvertSidToStringSidW(user->User.Sid, &text)) return false;
    *sid_text = text;
    LocalFree(text);
    return true;
}

bool CaptureDaclDescriptor(HKEY key, std::vector<BYTE>* descriptor) {
    if (!descriptor) return false;
    DWORD bytes = 0;
    LONG status = RegGetKeySecurity(
        key, DACL_SECURITY_INFORMATION, nullptr, &bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || bytes == 0 || bytes > 64 * 1024)
        return false;
    descriptor->resize(bytes);
    status = RegGetKeySecurity(key, DACL_SECURITY_INFORMATION,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor->data()), &bytes);
    if (status != ERROR_SUCCESS) {
        descriptor->clear();
        return false;
    }
    descriptor->resize(bytes);
    return IsValidSecurityDescriptor(descriptor->data()) != FALSE;
}

bool GetDaclFromDescriptor(const std::vector<BYTE>& descriptor, PACL* dacl) {
    BOOL present = FALSE;
    BOOL defaulted = FALSE;
    *dacl = nullptr;
    return !descriptor.empty() &&
        GetSecurityDescriptorDacl(
            reinterpret_cast<PSECURITY_DESCRIPTOR>(
                const_cast<BYTE*>(descriptor.data())),
            &present, dacl, &defaulted) != FALSE &&
        present && *dacl && IsValidAcl(*dacl);
}

bool ApplyProtectedDacl(HKEY key, PACL dacl) {
    return SetSecurityInfo(key, SE_REGISTRY_KEY, kDaclInformation,
        nullptr, nullptr, dacl, nullptr) == ERROR_SUCCESS;
}

bool HasAdministratorsAce(HKEY key, bool require_inherited) {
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
                const bool inherited = (header->AceFlags & INHERITED_ACE) != 0;
                if (EqualSid(&ace->SidStart, administrators) &&
                    (ace->Mask & kTemporaryRights) == kTemporaryRights &&
                    (!require_inherited || inherited)) {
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

bool HasInheritedCurrentUserFullAccess(HKEY key, const std::wstring& user_sid) {
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (GetSecurityInfo(key, SE_REGISTRY_KEY, DACL_SECURITY_INFORMATION,
            nullptr, nullptr, &dacl, nullptr, &descriptor) != ERROR_SUCCESS)
        return false;

    PSID user = nullptr;
    bool found = false;
    if (ConvertStringSidToSidW(user_sid.c_str(), &user)) {
        ACL_SIZE_INFORMATION info{};
        if (GetAclInformation(dacl, &info, sizeof(info), AclSizeInformation)) {
            for (DWORD i = 0; i < info.AceCount; ++i) {
                void* raw = nullptr;
                if (!GetAce(dacl, i, &raw)) continue;
                auto* header = static_cast<ACE_HEADER*>(raw);
                if (header->AceType != ACCESS_ALLOWED_ACE_TYPE ||
                    (header->AceFlags & INHERITED_ACE) == 0) continue;
                auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
                if (EqualSid(&ace->SidStart, user) &&
                    (ace->Mask & KEY_ALL_ACCESS) == KEY_ALL_ACCESS) {
                    found = true;
                    break;
                }
            }
        }
        LocalFree(user);
    }
    if (descriptor) LocalFree(descriptor);
    return found;
}

bool DaclIsProtected(const std::vector<BYTE>& descriptor) {
    if (descriptor.empty()) return false;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    return GetSecurityDescriptorControl(
        reinterpret_cast<PSECURITY_DESCRIPTOR>(
            const_cast<BYTE*>(descriptor.data())),
        &control, &revision) != FALSE &&
        (control & SE_DACL_PROTECTED) != 0;
}

bool DaclMatches(const std::vector<BYTE>& expected,
                 const std::vector<BYTE>& actual) {
    PACL expected_dacl = nullptr;
    PACL actual_dacl = nullptr;
    if (!GetDaclFromDescriptor(expected, &expected_dacl) ||
        !GetDaclFromDescriptor(actual, &actual_dacl)) return false;
    ACL_SIZE_INFORMATION expected_info{}, actual_info{};
    if (!GetAclInformation(expected_dacl, &expected_info,
            sizeof(expected_info), AclSizeInformation) ||
        !GetAclInformation(actual_dacl, &actual_info,
            sizeof(actual_info), AclSizeInformation)) return false;
    return expected_info.AceCount == actual_info.AceCount &&
           expected_info.AclBytesInUse == actual_info.AclBytesInUse &&
           std::memcmp(expected_dacl, actual_dacl,
                       expected_info.AclBytesInUse) == 0;
}

bool CreateKey(HKEY parent, const wchar_t* name, REGSAM access, HKEY* key) {
    DWORD disposition = 0;
    return RegCreateKeyExW(parent, name, 0, nullptr, 0, access, nullptr,
                           key, &disposition) == ERROR_SUCCESS;
}

int RunTest() {
    int failures = 0;
    std::wstring user_sid;
    if (!GetCurrentUserSidString(&user_sid)) {
        std::printf("FAIL: could not resolve the current user's SID (error=%lu)\n",
                    static_cast<unsigned long>(GetLastError()));
        return 1;
    }

    HKEY tests_root = nullptr;
    HKEY unique_root = nullptr;
    HKEY parent = nullptr;
    HKEY child = nullptr;
    std::wstring unique_path;
    const std::wstring base_path =
        L"Software\\MicBridgeAPO\\Tests\\Win10AclInheritance";

    if (!CreateKey(HKEY_CURRENT_USER, base_path.c_str(),
                   KEY_ALL_ACCESS, &tests_root)) {
        std::printf("FAIL: could not create the HKCU-only test root (error=%lu)\n",
                    static_cast<unsigned long>(GetLastError()));
        return 1;
    }

    unique_path = std::to_wstring(GetCurrentProcessId()) + L"-" +
                  std::to_wstring(GetTickCount64());
    if (!CreateKey(tests_root, unique_path.c_str(), KEY_ALL_ACCESS, &unique_root) ||
        !CreateKey(unique_root, L"EndpointParent", KEY_ALL_ACCESS, &parent)) {
        std::printf("FAIL: could not create isolated parent fixture (error=%lu)\n",
                    static_cast<unsigned long>(GetLastError()));
        if (parent) RegCloseKey(parent);
        if (unique_root) RegCloseKey(unique_root);
        RegCloseKey(tests_root);
        return 1;
    }

    // Establish an immutable, protected parent baseline. The current user
    // retains full access; its inheritable ACE is expected on the new child.
    const std::wstring baseline_sddl =
        L"D:P(A;CI;KA;;;" + user_sid + L")";
    PSECURITY_DESCRIPTOR baseline_sd = nullptr;
    PACL baseline_dacl = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            baseline_sddl.c_str(), SDDL_REVISION_1, &baseline_sd, nullptr)) {
        Report(false, "create protected baseline security descriptor", &failures);
        goto cleanup;
    }
    {
        BOOL present = FALSE, defaulted = FALSE;
        if (!GetSecurityDescriptorDacl(baseline_sd, &present,
                                       &baseline_dacl, &defaulted) ||
            !present || !baseline_dacl ||
            !ApplyProtectedDacl(parent, baseline_dacl)) {
            Report(false, "apply protected baseline DACL to parent", &failures);
            goto cleanup;
        }
    }

    {
        std::vector<BYTE> baseline_descriptor;
        Report(CaptureDaclDescriptor(parent, &baseline_descriptor) &&
                   DaclIsProtected(baseline_descriptor),
               "capture immutable protected parent DACL baseline", &failures);
        if (baseline_descriptor.empty() || !DaclIsProtected(baseline_descriptor))
            goto cleanup;

        PACL old_dacl = nullptr;
        if (!GetDaclFromDescriptor(baseline_descriptor, &old_dacl)) {
            Report(false, "read baseline parent DACL", &failures);
            goto cleanup;
        }

        PSID administrators = nullptr;
        if (!ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)) {
            Report(false, "resolve Administrators SID", &failures);
            goto cleanup;
        }

        EXPLICIT_ACCESSW grant{};
        grant.grfAccessPermissions = kTemporaryRights;
        grant.grfAccessMode = SET_ACCESS;
        grant.grfInheritance = SUB_CONTAINERS_AND_OBJECTS_INHERIT;
        grant.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        grant.Trustee.TrusteeType = TRUSTEE_IS_WELL_KNOWN_GROUP;
        grant.Trustee.ptstrName = static_cast<LPWSTR>(administrators);

        PACL temporary_dacl = nullptr;
        const DWORD acl_status = SetEntriesInAclW(
            1, &grant, old_dacl, &temporary_dacl);
        LocalFree(administrators);
        if (acl_status != ERROR_SUCCESS || !temporary_dacl ||
            !ApplyProtectedDacl(parent, temporary_dacl)) {
            if (temporary_dacl) LocalFree(temporary_dacl);
            Report(false, "apply limited inheritable temporary ACE to parent", &failures);
            goto cleanup;
        }
        LocalFree(temporary_dacl);

        Report(CreateKey(parent, L"FxProperties",
                         KEY_ALL_ACCESS, &child),
               "create FxProperties child while temporary parent ACE is active",
               &failures);
        if (!child) goto cleanup;

        Report(HasAdministratorsAce(child, true),
               "new child inherited the temporary Administrators ACE",
               &failures);

        PACL baseline_restore_dacl = nullptr;
        if (!GetDaclFromDescriptor(baseline_descriptor,
                                   &baseline_restore_dacl)) {
            Report(false, "read immutable baseline for parent restore", &failures);
            goto cleanup;
        }

        Report(ApplyProtectedDacl(parent, baseline_restore_dacl),
               "restore parent DACL from the original baseline using SetSecurityInfo",
               &failures);

        std::vector<BYTE> parent_after;
        Report(CaptureDaclDescriptor(parent, &parent_after) &&
                   DaclMatches(baseline_descriptor, parent_after) &&
                   DaclIsProtected(parent_after),
               "parent DACL and SE_DACL_PROTECTED flag match the original baseline",
               &failures);

        Report(!HasAdministratorsAce(parent, false),
               "temporary Administrators ACE is absent from restored parent",
               &failures);
        Report(!HasAdministratorsAce(child, false),
               "temporary Administrators ACE was removed from the newly-created child",
               &failures);
        Report(HasInheritedCurrentUserFullAccess(child, user_sid),
               "child retains the original inherited current-user ACE",
               &failures);
    }

cleanup:
    if (child) RegCloseKey(child);
    if (parent) RegCloseKey(parent);
    if (unique_root) RegCloseKey(unique_root);
    if (!unique_path.empty()) {
        RegDeleteTreeW(tests_root, unique_path.c_str());
        RegDeleteKeyW(tests_root, unique_path.c_str());
    }
    if (baseline_sd) LocalFree(baseline_sd);
    RegCloseKey(tests_root);
    std::printf("win10_registry_acl_inheritance_test: %s (%d failures)\n",
                failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
}

int main() {
    if (!IsWindows10Build19045()) {
        std::printf("SKIP/FAIL: this integration test requires Windows 10 22H2 build 19045.\n");
        return 2;
    }
    return RunTest();
}
