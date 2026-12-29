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

    // A missing target is a real RestoreTo failure. The override must stay
    // active so the caller can retry after the endpoint key is recreated.
    constexpr wchar_t retry_path[] =
        L"Software\\MicBridgeAPO\\Tests\\RegistrySecurityOverrideRetry";
    HKEY retry_key = nullptr;
    DWORD retry_disposition = 0;
    status = RegCreateKeyExW(HKEY_CURRENT_USER, retry_path, 0, nullptr, 0,
        KEY_READ | KEY_WRITE | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        nullptr, &retry_key, &retry_disposition);
    Check(status == ERROR_SUCCESS, "create restore retry fixture");
    if (status == ERROR_SUCCESS) {
        std::vector<std::uint8_t> retry_original;
        Check(CaptureDescriptor(retry_key, &retry_original),
              "capture restore retry baseline descriptor");
        RegCloseKey(retry_key);

        micbridge::platform::windows::RegistrySecurityOverride retry_override(
            HKEY_CURRENT_USER, retry_path);
        Check(retry_override.active(),
              "restore retry override should become active");
        if (retry_override.active()) {
            status = RegDeleteKeyW(HKEY_CURRENT_USER, retry_path);
            Check(status == ERROR_SUCCESS,
                  "remove target key to force durable restore failure");
            if (status == ERROR_SUCCESS) {
                Check(!retry_override.RestoreTo(retry_original),
                      "RestoreTo must fail when its target key is missing");
                Check(retry_override.active(),
                      "failed RestoreTo must retain active retry state");

                retry_key = nullptr;
                status = RegCreateKeyExW(HKEY_CURRENT_USER, retry_path, 0,
                    nullptr, 0,
                    KEY_READ | KEY_WRITE | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
                    nullptr, &retry_key, &retry_disposition);
                Check(status == ERROR_SUCCESS,
                      "recreate target key after restore failure");
                if (status == ERROR_SUCCESS) {
                    RegCloseKey(retry_key);
                    Check(retry_override.RestoreTo(retry_original),
                          "RestoreTo should succeed when missing target is recreated");
                    Check(!retry_override.active(),
                          "successful retry should clear active override state");
                    retry_key = nullptr;
                    status = RegOpenKeyExW(HKEY_CURRENT_USER, retry_path, 0,
                        READ_CONTROL, &retry_key);
                    Check(status == ERROR_SUCCESS,
                          "open recreated key after successful restore retry");
                    if (status == ERROR_SUCCESS) {
                        std::vector<std::uint8_t> retry_restored;
                        Check(CaptureDescriptor(retry_key, &retry_restored),
                              "capture descriptor after successful restore retry");
                        Check(!retry_original.empty() &&
                                  retry_original == retry_restored,
                              "retry must apply exact baseline descriptor");
                        RegCloseKey(retry_key);
                    }
                }
            }
        }
    }
    RegDeleteTreeW(HKEY_CURRENT_USER, retry_path);
    RegDeleteKeyW(HKEY_CURRENT_USER, retry_path);

    TestOpenRegistryHandleIsolatedFromPathReplacement();
    TestInheritancePropagationAndFailClosedPreflight();
    TestExistingFxPropertiesRestoresIndependentDescriptor();
    TestProtectedParentKeepsDaclProtection();

    RegCloseKey(key);
    RegDeleteTreeW(HKEY_CURRENT_USER, path);
    std::printf("registry_security_override_tests: %s (%d failures)\n",
        failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
