#include "platform/windows/registry_security_override.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <securitybaseapi.h>
#include <aclapi.h>
#include <sddl.h>

#include <cstdio>
#include <cstring>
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
                std::printf("DIAGNOSTIC: AdjustTokenPrivileges returned TRUE=%u; immediate GetLastError=%lu\\n",
                    override.adjust_returned_true() ? 1u : 0u,
                    static_cast<unsigned long>(override.adjust_last_error()));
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

    RegCloseKey(key);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    std::printf("registry_security_override_tests: %s (%d failures)\n",
        failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
