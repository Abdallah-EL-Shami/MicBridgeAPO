#include "platform/windows/windows_endpoint_registry.h"
#include "platform/windows/registry_security_override.h"
#include "platform/windows/registry_ownership_transaction.h"
#include "diagnostics/diagnostic_log.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
#include <cstdio>
#endif
#include <sddl.h>
#include <objbase.h>

#include <algorithm>
#include <limits>
#include <map>
#include <string>
#include <vector>

namespace micbridge::platform::windows {
namespace {

class WindowsEndpointTemporaryKeyLease final
    : public device::IEndpointTemporaryKeyLease {
public:
    WindowsEndpointTemporaryKeyLease(HKEY temporary, HKEY marker,
                                     std::wstring endpoint_id,
                                     std::wstring operation_id,
                                     std::wstring expected_class,
                                     bool already_published = false) noexcept
        : temporary_(temporary), marker_(marker),
          endpoint_id_(std::move(endpoint_id)),
          operation_id_(std::move(operation_id)),
          expected_class_(std::move(expected_class)),
          published_(already_published) {}
    ~WindowsEndpointTemporaryKeyLease() override {
        if (marker_) RegCloseKey(marker_);
        if (temporary_) RegCloseKey(temporary_);
    }
    bool PopulateAndValidate(
        const device::EndpointRegistryTreeSnapshot& snapshot) override;
    bool PopulateAndValidate(
        const device::EndpointBaselineRestoreImage& image) override;
    bool PublishToBaselineKey() override;
    WindowsEndpointTemporaryKeyLease(const WindowsEndpointTemporaryKeyLease&) = delete;
    WindowsEndpointTemporaryKeyLease& operator=(
        const WindowsEndpointTemporaryKeyLease&) = delete;
private:
    HKEY temporary_ = nullptr;
    HKEY marker_ = nullptr;
    std::wstring endpoint_id_;
    std::wstring operation_id_;
    std::wstring expected_class_;
    bool population_validated_ = false;
    bool published_ = false;
};
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
WindowsEndpointRegistry::OverrideFactoryForTesting g_override_factory_for_testing = nullptr;
WindowsEndpointRegistry::FxKeyExistsFunctionForTesting g_fx_key_exists_for_testing = nullptr;
HKEY g_registry_root_for_testing = nullptr;
WindowsEndpointRegistry::BeforeOwnedFxValueWriteHookForTesting
    g_before_owned_fx_value_write_hook = nullptr;
WindowsEndpointRegistry::AfterRestoreSecurityHandleOpenHookForTesting
    g_after_restore_security_handle_open_hook = nullptr;
WindowsEndpointRegistry::BeforeTemporaryValueWriteHookForTesting
    g_before_temporary_value_write_hook = nullptr;
#endif
HKEY RegistryRoot() noexcept {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (g_registry_root_for_testing) return g_registry_root_for_testing;
#endif
    return HKEY_LOCAL_MACHINE;
}


class RegistrySecurityOverrideAdapter final
    : public IRegistrySecurityOverride {
public:
    RegistrySecurityOverrideAdapter(
        HKEY root, const std::wstring& path, bool grant_inheritance)
        : implementation_(root, path, grant_inheritance) {}

    bool active() const noexcept override { return implementation_.active(); }
    bool has_target_handle() const noexcept override {
        return implementation_.has_target_handle();
    }
    HKEY target_handle() const noexcept override {
        return implementation_.target_handle();
    }
    DWORD error() const noexcept override { return implementation_.error(); }
    DWORD failure_stage() const noexcept override {
        return implementation_.failure_stage();
    }
    bool adjust_returned_true() const noexcept override {
        return implementation_.adjust_returned_true();
    }
    DWORD adjust_last_error() const noexcept override {
        return implementation_.adjust_last_error();
    }
    bool RestoreTo(const std::vector<std::uint8_t>& descriptor) noexcept override {
        return implementation_.RestoreTo(descriptor);
    }
    bool RestoreToWithInheritance(
        const std::vector<std::uint8_t>& descriptor) noexcept override {
        return implementation_.RestoreToWithInheritance(descriptor);
    }

private:
    RegistrySecurityOverride implementation_;
};

std::unique_ptr<IRegistrySecurityOverride> CreateRegistrySecurityOverride(
    HKEY root, const std::wstring& path, bool grant_inheritance) {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (g_override_factory_for_testing)
        return g_override_factory_for_testing(root, path, grant_inheritance);
#endif
    return std::make_unique<RegistrySecurityOverrideAdapter>(
        root, path, grant_inheritance);
}
constexpr wchar_t kCaptureRoot[] =
    L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture";
constexpr wchar_t kFxSubkey[] = L"FxProperties";

bool IsHexDigit(wchar_t value) {
    return (value >= L'0' && value <= L'9') ||
           (value >= L'a' && value <= L'f') ||
           (value >= L'A' && value <= L'F');
}

bool ResolveFxPath(const std::wstring& endpoint_id, std::wstring* path) {
    // Match the exact canonical form accepted by the legacy device manager:
    // {0.0.1.XXXXXXXX}.{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}
    if (!path || endpoint_id.size() != 55 ||
        endpoint_id.compare(0, 7, L"{0.0.1.") != 0 ||
        endpoint_id[15] != L'}' || endpoint_id[16] != L'.' ||
        endpoint_id[17] != L'{') return false;
    for (size_t i = 7; i < 15; ++i)
        if (!IsHexDigit(endpoint_id[i])) return false;
    for (size_t i = 18; i < endpoint_id.size(); ++i) {
        if (i == 26 || i == 31 || i == 36 || i == 41) {
            if (endpoint_id[i] != L'-') return false;
        } else if (i == 54) {
            if (endpoint_id[i] != L'}') return false;
        } else if (!IsHexDigit(endpoint_id[i])) {
            return false;
        }
    }
    GUID id{};
    if (FAILED(CLSIDFromString(endpoint_id.substr(17).c_str(), &id))) return false;
    wchar_t guid_text[40]{};
    if (StringFromGUID2(id, guid_text, 40) == 0) return false;
    *path = std::wstring(kCaptureRoot) + L"\\" + guid_text + L"\\" + kFxSubkey;
    return true;
}

bool ResolveFxOwnershipMarkerPath(const std::wstring& endpoint_id,
                                  std::wstring* marker_path) {
    std::wstring ignored_fx_path;
    if (!marker_path || !ResolveFxPath(endpoint_id, &ignored_fx_path))
        return false;
    GUID id{};
    if (FAILED(CLSIDFromString(endpoint_id.substr(17).c_str(), &id)))
        return false;
    wchar_t guid_text[40]{};
    if (StringFromGUID2(id, guid_text, 40) == 0) return false;
    *marker_path = std::wstring(
        L"SOFTWARE\\MicBridgeAPO\\EndpointOwnership\\") + guid_text;
    return true;
}

LONG OpenFxKey(const std::wstring& endpoint_id, REGSAM access, HKEY* key) {
    if (!key) return ERROR_INVALID_PARAMETER;
    *key = nullptr;
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) return ERROR_INVALID_NAME;
    return RegOpenKeyExW(RegistryRoot(), path.c_str(), 0, access, key);
}
bool IsUsableDaclDescriptor(
    const std::vector<std::uint8_t>& descriptor) {
    if (descriptor.empty() ||
        !IsValidSecurityDescriptor(
            const_cast<std::uint8_t*>(descriptor.data())))
        return false;
    BOOL present = FALSE, defaulted = FALSE;
    PACL dacl = nullptr;
    return GetSecurityDescriptorDacl(
               reinterpret_cast<PSECURITY_DESCRIPTOR>(
                   const_cast<std::uint8_t*>(descriptor.data())),
               &present, &dacl, &defaulted) != FALSE &&
           present && dacl && IsValidAcl(dacl);
}

bool BaselineHasTemporaryAdminGrant(
    const std::vector<std::uint8_t>& descriptor) {
    if (descriptor.empty()) return false;
    BOOL present = FALSE, defaulted = FALSE;
    PACL dacl = nullptr;
    if (!GetSecurityDescriptorDacl(
            reinterpret_cast<PSECURITY_DESCRIPTOR>(
                const_cast<std::uint8_t*>(descriptor.data())),
            &present, &dacl, &defaulted) || !present || !dacl)
        return false;
    PSID administrators = nullptr;
    if (!ConvertStringSidToSidW(L"S-1-5-32-544", &administrators))
        return false;
    bool found = false;
    ACL_SIZE_INFORMATION info{};
    if (GetAclInformation(dacl, &info, sizeof(info), AclSizeInformation)) {
        for (DWORD i = 0; i < info.AceCount; ++i) {
            void* raw = nullptr;
            if (!GetAce(dacl, i, &raw)) continue;
            auto* header = static_cast<ACE_HEADER*>(raw);
            if (header->AceType != ACCESS_ALLOWED_ACE_TYPE ||
                (header->AceFlags & (CONTAINER_INHERIT_ACE | OBJECT_INHERIT_ACE)) !=
                    (CONTAINER_INHERIT_ACE | OBJECT_INHERIT_ACE))
                continue;
            auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
            if (ace->Mask == (KEY_CREATE_SUB_KEY | KEY_SET_VALUE) &&
                EqualSid(&ace->SidStart, administrators)) {
                found = true;
                break;
            }
        }
    }
    LocalFree(administrators);
    return found;
}

bool ValidateCapturedSecurityDescriptor(
    const std::vector<std::uint8_t>& descriptor) {
    constexpr size_t kMaximumDescriptorBytes = 64 * 1024;
    if (descriptor.empty() || descriptor.size() > kMaximumDescriptorBytes)
        return false;

    auto* security_descriptor =
        reinterpret_cast<PSECURITY_DESCRIPTOR>(
            const_cast<std::uint8_t*>(descriptor.data()));
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    if (!IsValidSecurityDescriptor(security_descriptor) ||
        !GetSecurityDescriptorControl(security_descriptor, &control, &revision) ||
        (control & SE_SELF_RELATIVE) == 0)
        return false;

    // The legacy installer captured Owner, Group and Access (DACL). Require
    // the owner and group SIDs to be present, and validate a non-null DACL.
    // An absent or NULL DACL is preserved as-is because it has distinct
    // Windows security semantics and must not be silently normalized.
    PSID owner = nullptr;
    PSID group = nullptr;
    BOOL owner_defaulted = FALSE;
    BOOL group_defaulted = FALSE;
    if (!GetSecurityDescriptorOwner(security_descriptor, &owner,
                                    &owner_defaulted) ||
        !owner || !IsValidSid(owner) ||
        !GetSecurityDescriptorGroup(security_descriptor, &group,
                                    &group_defaulted) ||
        !group || !IsValidSid(group))
        return false;

    BOOL dacl_present = FALSE;
    BOOL dacl_defaulted = FALSE;
    PACL dacl = nullptr;
    if (!GetSecurityDescriptorDacl(security_descriptor, &dacl_present,
                                   &dacl, &dacl_defaulted))
        return false;
    return !dacl_present || !dacl || IsValidAcl(dacl);
}

void LogRegistryFailure(const wchar_t* stage, const std::wstring& endpoint_id,
                        const std::wstring& value_name, LONG status) {
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", stage, L"FAIL",
        L"endpoint=" + endpoint_id + L" value=" +
        (value_name.empty() ? L"(key)" : value_name) +
        L" win32=" + std::to_wstring(status));
}
bool ReadRegistryValueFromHandle(
    HKEY key, const std::wstring& endpoint_id, const std::wstring& value_name,
    std::optional<device::RegistryValue>* value) {
    if (!key || !value) return false;
    value->reset();
    DWORD type = 0, bytes = 0;
    LONG status = RegQueryValueExW(
        key, value_name.c_str(), nullptr, &type, nullptr, &bytes);
    if (status == ERROR_FILE_NOT_FOUND) return true;
    if (status != ERROR_SUCCESS || bytes > 1024 * 1024 ||
        ((type == REG_SZ || type == REG_MULTI_SZ ||
          type == REG_EXPAND_SZ || type == REG_LINK) &&
         bytes % sizeof(wchar_t) != 0)) {
        LogRegistryFailure(L"ReadValue.QuerySize", endpoint_id, value_name,
            status == ERROR_SUCCESS ? ERROR_INVALID_DATA : status);
        return false;
    }
    std::vector<BYTE> buffer(static_cast<size_t>(bytes) + sizeof(wchar_t) * 2, 0);
    status = RegQueryValueExW(key, value_name.c_str(), nullptr, &type,
        buffer.empty() ? nullptr : buffer.data(), &bytes);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"ReadValue.QueryData", endpoint_id, value_name, status);
        return false;
    }
    device::RegistryValue result;
    if (type == REG_SZ) {
        if (bytes % sizeof(wchar_t) != 0) return false;
        const wchar_t* text = reinterpret_cast<const wchar_t*>(buffer.data());
        size_t chars = bytes / sizeof(wchar_t);
        if (chars && text[chars - 1] == L'\0') --chars;
        result.kind = device::RegistryValueKind::String;
        result.native_type = type;
        result.raw_data.assign(buffer.begin(), buffer.begin() + bytes);
        result.string_value.assign(text, chars);
    } else if (type == REG_MULTI_SZ) {
        if (bytes % sizeof(wchar_t) != 0) return false;
        const wchar_t* text = reinterpret_cast<const wchar_t*>(buffer.data());
        const size_t chars = bytes / sizeof(wchar_t);
        result.kind = device::RegistryValueKind::MultiString;
        result.native_type = type;
        result.raw_data.assign(buffer.begin(), buffer.begin() + bytes);
        size_t pos = 0;
        while (pos < chars && text[pos] != L'\0') {
            const size_t first = pos;
            while (pos < chars && text[pos] != L'\0') ++pos;
            result.multi_string_value.emplace_back(text + first, pos - first);
            if (pos < chars) ++pos;
        }
    } else {
        result.kind = device::RegistryValueKind::Raw;
        result.native_type = type;
        result.raw_data.assign(buffer.begin(), buffer.begin() + bytes);
    }

    *value = std::move(result);
    return true;
}

struct RegistryTreeCaptureBudget {
    size_t keys = 0;
    size_t values = 0;
    size_t bytes = 0;
};

bool CaptureRegistryTreeNode(
    HKEY key, const std::wstring& relative_path,
    const std::wstring& endpoint_id,
    device::EndpointRegistryTreeSnapshot* snapshot,
    RegistryTreeCaptureBudget* budget, size_t depth) {
    constexpr DWORD kMaxDepth = 32;
    constexpr size_t kMaxKeys = 256;
    constexpr size_t kMaxValues = 16384;
    constexpr size_t kMaxBytes = 16 * 1024 * 1024;
    constexpr DWORD kMaxValueBytes = 1024 * 1024;
    constexpr DWORD kMaxClassChars = 255;
    constexpr DWORD kMaxNameChars = 32767;
    constexpr DWORD kMaxSecurityBytes = 64 * 1024;
    if (!key || !snapshot || !budget || depth > kMaxDepth ||
        ++budget->keys > kMaxKeys) return false;

    FILETIME before{}, after{};
    DWORD subkeys = 0, max_subkey_name = 0, values = 0;
    DWORD max_value_name = 0, max_value_data = 0, class_chars = kMaxClassChars + 1;
    std::vector<wchar_t> class_name(static_cast<size_t>(class_chars) + 1, L'\0');
    LONG status = RegQueryInfoKeyW(
        key, class_name.data(), &class_chars, nullptr, &subkeys,
        &max_subkey_name, nullptr, &values, &max_value_name,
        &max_value_data, nullptr, &before);
    if (status != ERROR_SUCCESS || class_chars > kMaxClassChars ||
        max_subkey_name > kMaxNameChars || max_value_name > kMaxNameChars ||
        max_value_data > kMaxValueBytes || values > kMaxValues - budget->values)
        return false;

    device::RegistryKeyTreeSnapshot node;
    node.relative_path = relative_path;
    node.exists = true;
    node.class_name.assign(class_name.data(), class_chars);

    DWORD security_bytes = 0;
    constexpr SECURITY_INFORMATION requested = OWNER_SECURITY_INFORMATION |
        GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
    status = RegGetKeySecurity(key, requested, nullptr, &security_bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || security_bytes == 0 ||
        security_bytes > kMaxSecurityBytes) return false;
    node.security.self_relative_descriptor.resize(security_bytes);
    status = RegGetKeySecurity(
        key, requested,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(
            node.security.self_relative_descriptor.data()),
        &security_bytes);
    if (status != ERROR_SUCCESS) return false;
    node.security.self_relative_descriptor.resize(security_bytes);
    if (!ValidateCapturedSecurityDescriptor(
            node.security.self_relative_descriptor)) return false;
    node.security.captured = true;
    budget->bytes += security_bytes;
    if (budget->bytes > kMaxBytes) return false;

    std::vector<wchar_t> value_name(static_cast<size_t>(max_value_name) + 2);
    std::vector<BYTE> value_data(static_cast<size_t>(max_value_data) + 2);
    node.values.reserve(values);
    for (DWORD i = 0; i < values; ++i) {
        DWORD name_chars = static_cast<DWORD>(value_name.size());
        DWORD data_bytes = static_cast<DWORD>(value_data.size());
        DWORD type = 0;
        status = RegEnumValueW(key, i, value_name.data(), &name_chars,
                               nullptr, &type, value_data.data(), &data_bytes);
        if (status != ERROR_SUCCESS || data_bytes > kMaxValueBytes ||
            name_chars > kMaxNameChars) return false;
        budget->bytes += static_cast<size_t>(name_chars) * sizeof(wchar_t) +
                         data_bytes;
        if (++budget->values > kMaxValues || budget->bytes > kMaxBytes)
            return false;
        device::NamedRegistryValue item;
        item.name.assign(value_name.data(), name_chars);
        item.value.kind = device::RegistryValueKind::Raw;
        item.value.native_type = type;
        item.value.raw_data.assign(value_data.begin(),
                                   value_data.begin() + data_bytes);
        node.values.push_back(std::move(item));
    }
    node.values_captured = true;
    snapshot->fx_properties_keys.push_back(std::move(node));

    std::vector<wchar_t> child_name(
        static_cast<size_t>(max_subkey_name) + 2, L'\0');
    for (DWORD i = 0; i < subkeys; ++i) {
        DWORD child_chars = static_cast<DWORD>(child_name.size());
        FILETIME child_time{};
        status = RegEnumKeyExW(key, i, child_name.data(), &child_chars,
                               nullptr, nullptr, nullptr, &child_time);
        if (status != ERROR_SUCCESS || child_chars > kMaxNameChars)
            return false;
        HKEY child = nullptr;
        status = RegOpenKeyExW(key, child_name.data(), 0,
                               KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS |
                                   READ_CONTROL, &child);
        if (status != ERROR_SUCCESS) return false;
        const std::wstring child_path = relative_path.empty()
            ? std::wstring(child_name.data(), child_chars)
            : relative_path + L"\\" +
                  std::wstring(child_name.data(), child_chars);
        const bool captured = CaptureRegistryTreeNode(
            child, child_path, endpoint_id, snapshot, budget, depth + 1);
        RegCloseKey(child);
        if (!captured) return false;
    }

    DWORD after_subkeys = 0, after_values = 0;
    status = RegQueryInfoKeyW(key, nullptr, nullptr, nullptr, &after_subkeys,
                              nullptr, nullptr, &after_values, nullptr,
                              nullptr, nullptr, &after);
    if (status != ERROR_SUCCESS || after_subkeys != subkeys ||
        after_values != values ||
        CompareFileTime(&before, &after) != 0) return false;
    return true;
}


bool SameRegistryName(const std::wstring& left, const std::wstring& right) {
    return CompareStringOrdinal(left.c_str(), -1, right.c_str(), -1, TRUE) == CSTR_EQUAL;
}
bool ReadKeyClass(HKEY key, std::wstring* value) {
    if (!key || !value) return false;
    wchar_t buffer[256]{}; DWORD chars = 255;
    const LONG status = RegQueryInfoKeyW(key, buffer, &chars, nullptr, nullptr,
        nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS || chars > 255) return false;
    value->assign(buffer, chars); return true;
}

bool SameRegistrySecurityDescriptor(
    const std::vector<std::uint8_t>& left,
    const std::vector<std::uint8_t>& right) {
    if (!ValidateCapturedSecurityDescriptor(left) ||
        !ValidateCapturedSecurityDescriptor(right)) return false;
    auto* a = reinterpret_cast<PSECURITY_DESCRIPTOR>(
        const_cast<std::uint8_t*>(left.data()));
    auto* b = reinterpret_cast<PSECURITY_DESCRIPTOR>(
        const_cast<std::uint8_t*>(right.data()));
    PSID owner_a = nullptr, owner_b = nullptr, group_a = nullptr, group_b = nullptr;
    BOOL owner_defaulted_a = FALSE, owner_defaulted_b = FALSE;
    BOOL group_defaulted_a = FALSE, group_defaulted_b = FALSE;
    if (!GetSecurityDescriptorOwner(a, &owner_a, &owner_defaulted_a) ||
        !GetSecurityDescriptorOwner(b, &owner_b, &owner_defaulted_b) ||
        !GetSecurityDescriptorGroup(a, &group_a, &group_defaulted_a) ||
        !GetSecurityDescriptorGroup(b, &group_b, &group_defaulted_b) ||
        owner_defaulted_a != owner_defaulted_b ||
        group_defaulted_a != group_defaulted_b ||
        !EqualSid(owner_a, owner_b) || !EqualSid(group_a, group_b))
        return false;
    BOOL present_a = FALSE, present_b = FALSE, defaulted_a = FALSE, defaulted_b = FALSE;
    PACL dacl_a = nullptr, dacl_b = nullptr;
    if (!GetSecurityDescriptorDacl(a, &present_a, &dacl_a, &defaulted_a) ||
        !GetSecurityDescriptorDacl(b, &present_b, &dacl_b, &defaulted_b) ||
        present_a != present_b || defaulted_a != defaulted_b)
        return false;
    if (!present_a || !dacl_a || !dacl_b) return dacl_a == dacl_b;
    return dacl_a->AclSize == dacl_b->AclSize &&
        std::memcmp(dacl_a, dacl_b, dacl_a->AclSize) == 0;
}

bool ValidateTemporarySnapshot(
    const std::map<std::wstring, HKEY>& handles,
    const device::EndpointRegistryTreeSnapshot& expected) {
    if (handles.size() != expected.fx_properties_keys.size()) return false;
    for (const auto& wanted : expected.fx_properties_keys) {
        const auto opened = handles.find(wanted.relative_path);
        if (opened == handles.end() || !opened->second) return false;
        HKEY key = opened->second;
        std::wstring actual_class;
        if (!ReadKeyClass(key, &actual_class) || actual_class != wanted.class_name)
            return false;

        DWORD security_bytes = 0;
        constexpr SECURITY_INFORMATION requested = OWNER_SECURITY_INFORMATION |
            GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
        LONG status = RegGetKeySecurity(key, requested, nullptr, &security_bytes);
        if (status != ERROR_INSUFFICIENT_BUFFER || security_bytes == 0 ||
            security_bytes > 64 * 1024) return false;
        std::vector<std::uint8_t> descriptor(security_bytes);
        status = RegGetKeySecurity(key, requested,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor.data()), &security_bytes);
        if (status != ERROR_SUCCESS) return false;
        descriptor.resize(security_bytes);
        if (!SameRegistrySecurityDescriptor(
                descriptor, wanted.security.self_relative_descriptor)) return false;

        DWORD subkeys = 0, values = 0, max_subkey = 0, max_value = 0, max_data = 0;
        status = RegQueryInfoKeyW(key, nullptr, nullptr, nullptr, &subkeys,
            &max_subkey, nullptr, &values, &max_value, &max_data, nullptr, nullptr);
        if (status != ERROR_SUCCESS || values != wanted.values.size()) return false;
        size_t expected_children = 0;
        for (const auto& candidate : expected.fx_properties_keys) {
            const size_t slash = candidate.relative_path.find_last_of(L'\\');
            const std::wstring parent = slash == std::wstring::npos ? L"" :
                candidate.relative_path.substr(0, slash);
            if (!candidate.relative_path.empty() && parent == wanted.relative_path)
                ++expected_children;
        }
        if (subkeys != expected_children) return false;

        std::vector<bool> seen(wanted.values.size(), false);
        std::vector<wchar_t> name(static_cast<size_t>(max_value) + 2);
        std::vector<BYTE> data(static_cast<size_t>(max_data) + 2);
        for (DWORD i = 0; i < values; ++i) {
            DWORD name_chars = static_cast<DWORD>(name.size());
            DWORD data_bytes = static_cast<DWORD>(data.size());
            DWORD type = 0;
            status = RegEnumValueW(key, i, name.data(), &name_chars, nullptr,
                                   &type, data.data(), &data_bytes);
            if (status != ERROR_SUCCESS) return false;
            size_t match = wanted.values.size();
            for (size_t n = 0; n < wanted.values.size(); ++n)
                if (SameRegistryName(name.data(), wanted.values[n].name)) {
                    match = n; break;
                }
            if (match == wanted.values.size() || seen[match]) return false;
            const auto& source = wanted.values[match];
            if (type != source.value.native_type ||
                data_bytes != source.value.raw_data.size() ||
                !std::equal(source.value.raw_data.begin(), source.value.raw_data.end(),
                            data.begin())) return false;
            seen[match] = true;
        }
        if (std::find(seen.begin(), seen.end(), false) != seen.end()) return false;

        std::vector<std::wstring> expected_child_names;
        for (const auto& candidate : expected.fx_properties_keys) {
            const size_t slash = candidate.relative_path.find_last_of(L'\\');
            const std::wstring parent = slash == std::wstring::npos ? L"" :
                candidate.relative_path.substr(0, slash);
            if (!candidate.relative_path.empty() && parent == wanted.relative_path)
                expected_child_names.push_back(slash == std::wstring::npos
                    ? candidate.relative_path : candidate.relative_path.substr(slash + 1));
        }
        std::vector<wchar_t> child_name(static_cast<size_t>(max_subkey) + 2, L'\0');
        for (DWORD i = 0; i < subkeys; ++i) {
            DWORD chars = static_cast<DWORD>(child_name.size());
            status = RegEnumKeyExW(key, i, child_name.data(), &chars, nullptr,
                                   nullptr, nullptr, nullptr);
            if (status != ERROR_SUCCESS) return false;
            const std::wstring observed(child_name.data(), chars);
            if (std::none_of(expected_child_names.begin(), expected_child_names.end(),
                [&](const auto& item) { return SameRegistryName(item, observed); }))
                return false;
        }
    }
    return true;
}

}

LONG CreateOwnedFxKeyForWrite(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    bool baseline_fx_key_existed,
    std::wstring* operation_id,
    HKEY* created_target_handle) {
    if (created_target_handle) *created_target_handle = nullptr;
    if (!operation_id || target_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || target_key_path == marker_key_path)
        return ERROR_INVALID_PARAMETER;
    operation_id->clear();
    if (baseline_fx_key_existed) return ERROR_ACCESS_DENIED;
    return CreateRegistryKeyWithOwnershipMarker(
        hive, target_key_path, marker_key_path, endpoint_id, operation_id,
        created_target_handle);
}

LONG CreateOwnedFxKeyForWriteForOperation(
    HKEY hive, const std::wstring& target_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    bool baseline_fx_key_existed, const std::wstring& operation_id,
    HKEY* created_target_handle) {
    if (created_target_handle) *created_target_handle = nullptr;
    if (!hive || target_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || target_key_path == marker_key_path ||
        operation_id.size() != 38)
        return ERROR_INVALID_PARAMETER;
    if (baseline_fx_key_existed) return ERROR_ACCESS_DENIED;
    return CreateRegistryKeyWithOwnershipMarkerForOperation(
        hive, target_key_path, marker_key_path, endpoint_id, operation_id,
        created_target_handle);
}

WindowsEndpointRegistry::~WindowsEndpointRegistry() = default;

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
void WindowsEndpointRegistry::SetOverrideFactoryForTesting(
    OverrideFactoryForTesting factory) noexcept {
    g_override_factory_for_testing = factory;
}

void WindowsEndpointRegistry::SetFxKeyExistsForTesting(
    FxKeyExistsFunctionForTesting function) noexcept {
    g_fx_key_exists_for_testing = function;
}

void WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY root) noexcept {
    g_registry_root_for_testing = root;
}

void WindowsEndpointRegistry::SetBeforeOwnedFxValueWriteHookForTesting(
    BeforeOwnedFxValueWriteHookForTesting hook) noexcept {
    g_before_owned_fx_value_write_hook = hook;
}

void WindowsEndpointRegistry::SetAfterRestoreSecurityHandleOpenHookForTesting(
    AfterRestoreSecurityHandleOpenHookForTesting hook) noexcept {
    g_after_restore_security_handle_open_hook = hook;
}

void WindowsEndpointRegistry::SetBeforeTemporaryValueWriteHookForTesting(
    BeforeTemporaryValueWriteHookForTesting hook) noexcept {
    g_before_temporary_value_write_hook = hook;
}
#endif

bool WindowsEndpointRegistry::PrepareAttachSecurity(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline) {
    attach_operation_context_active_ = false;
    attach_operation_id_.clear();
    return PrepareAttachSecurity(endpoint_id, baseline,
                                 device::EndpointOperationIntent{});
}

bool WindowsEndpointRegistry::PrepareAttachSecurity(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline,
    const device::EndpointOperationIntent& intent) {
    attach_operation_context_active_ = !intent.operation_id.empty();
    attach_operation_id_.clear();
    if (!intent.operation_id.empty()) {
        if (intent.endpoint_id != endpoint_id ||
            intent.kind != device::EndpointOperationKind::Attach ||
            intent.stage != device::EndpointOperationStage::IntentPersisted ||
            intent.operation_id.size() != 38 ||
            intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id) {
            LogRegistryFailure(L"AttachSecurity.ValidateJournalIntent", endpoint_id,
                               L"", ERROR_INVALID_DATA);
            return false;
        }
        attach_operation_id_ = intent.operation_id;
    }
    if (attach_parent_override_ || attach_fx_override_) {
        LogRegistryFailure(L"AttachSecurity.State", endpoint_id, L"",
                           ERROR_BUSY);
        return false;
    }
    if (!ValidateSecurityDescriptor(baseline.device_key_security) ||
        (baseline.fx_key_existed &&
         !ValidateSecurityDescriptor(baseline.fx_key_security))) {
        LogRegistryFailure(L"AttachSecurity.ValidateBaseline", endpoint_id,
                           L"", ERROR_INVALID_SECURITY_DESCR);
        return false;
    }

    std::wstring fx_path;
    if (!ResolveFxPath(endpoint_id, &fx_path)) {
        LogRegistryFailure(L"AttachSecurity.ResolveFxPath", endpoint_id, L"",
                           ERROR_INVALID_NAME);
        return false;
    }
    const size_t slash = fx_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) {
        LogRegistryFailure(L"AttachSecurity.ResolveParentPath", endpoint_id,
                           L"", ERROR_INVALID_NAME);
        return false;
    }
    const std::wstring parent_path = fx_path.substr(0, slash);

    bool fx_exists = false;
    if (!FxKeyExists(endpoint_id, &fx_exists)) {
        LogRegistryFailure(L"AttachSecurity.FxKeyExists", endpoint_id, L"",
                           ERROR_GEN_FAILURE);
        return false;
    }
    if (!baseline.fx_key_existed && fx_exists) {
        // The immutable baseline says FxProperties was absent at first
        // capture, but it now exists. It may have been created by Windows or
        // another component after that capture. Preserve the key and every
        // foreign value; the restored parent DACL must remove only the
        // temporary inherited ACE. Final detach verification will report
        // INCOMPLETE while the key remains, without rewriting the baseline.
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"AttachSecurity.FxKeyAppearedAfterBaseline",
            L"PRESERVED",
            L"endpoint=" + endpoint_id +
            L" baseline_fx_key_existed=0 live_fx_key_exists=1" +
            L" action=preserve_key_and_values_restore_parent_acl");
    }

    const auto log_override_failure = [&](const wchar_t* stage,
                                          const wchar_t* target,
                                          const IRegistrySecurityOverride& value) {
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", stage, L"FAIL",
            L"endpoint=" + endpoint_id + L" target=" + target +
            L" failure_stage=" + std::to_wstring(value.failure_stage()) +
            L" win32=" + std::to_wstring(value.error()) +
            L" adjust_returned_true=" +
            std::to_wstring(value.adjust_returned_true() ? 1 : 0) +
            L" adjust_last_error=" +
            std::to_wstring(value.adjust_last_error()));
    };

    attach_parent_override_ =
        CreateRegistrySecurityOverride(RegistryRoot(), parent_path, true);
    if (!attach_parent_override_->active()) {
        log_override_failure(L"AttachSecurity.ParentOverride", L"parent",
                             *attach_parent_override_);
        // Retain a successfully opened target handle even if construction
        // failed after a partial mutation or before a durable baseline apply.
        if (!attach_parent_override_->has_target_handle())
            attach_parent_override_.reset();
        return false;
    }

    attach_fx_originally_existed_ = baseline.fx_key_existed;
    attach_fx_restore_required_ = false;
    attach_parent_restored_ = false;
    if (baseline.fx_key_existed) {
        if (!baseline.fx_values_captured) {
            LogRegistryFailure(L"AttachSecurity.BaselineValuesMissing", endpoint_id,
                               L"", ERROR_INVALID_DATA);
            return false;
        }

        if (!fx_exists) {
            HKEY recreated_fx_key = nullptr;
            DWORD disposition = 0;
            LONG create_status = RegCreateKeyExW(
                RegistryRoot(), fx_path.c_str(), 0, nullptr, 0,
                KEY_QUERY_VALUE | KEY_SET_VALUE | READ_CONTROL | WRITE_DAC,
                nullptr, &recreated_fx_key, &disposition);
            if (create_status != ERROR_SUCCESS) {
                LogRegistryFailure(L"AttachSecurity.RecreateFxKey", endpoint_id,
                                   L"", create_status);
                return false;
            }
            RegCloseKey(recreated_fx_key);
            recreated_fx_key = nullptr;

            if (disposition == REG_CREATED_NEW_KEY) {
                // We have positive ownership evidence: RegCreateKeyEx created
                // this key in this operation. Its immutable baseline descriptor
                // must be restored even if applying the temporary override fails
                // after a partial Owner/DACL mutation.
                attach_fx_restore_required_ = true;
                attach_fx_override_ =
                    CreateRegistrySecurityOverride(
                        RegistryRoot(), fx_path, false);
                if (!attach_fx_override_->active()) {
                    log_override_failure(L"AttachSecurity.RecreatedFxOverride",
                                         L"FxProperties", *attach_fx_override_);
                    if (!attach_fx_override_->has_target_handle())
                        attach_fx_override_.reset();
                    return false;
                }

                HKEY restore_key = nullptr;
                LONG open_status = RegOpenKeyExW(
                    RegistryRoot(), fx_path.c_str(), 0, KEY_SET_VALUE,
                    &restore_key);
                if (open_status != ERROR_SUCCESS) {
                    LogRegistryFailure(L"AttachSecurity.RestoreBaselineValues.Open",
                                       endpoint_id, L"", open_status);
                    return false;
                }
                for (const auto& item : baseline.fx_values) {
                    if (item.value.raw_data.size() >
                        static_cast<size_t>(MAXDWORD)) {
                        RegCloseKey(restore_key);
                        LogRegistryFailure(
                            L"AttachSecurity.RestoreBaselineValues.Size",
                            endpoint_id, item.name, ERROR_INVALID_DATA);
                        return false;
                    }
                    const BYTE* bytes = item.value.raw_data.empty()
                        ? nullptr : item.value.raw_data.data();
                    const LONG write_status = RegSetValueExW(
                        restore_key, item.name.c_str(), 0,
                        item.value.native_type, bytes,
                        static_cast<DWORD>(item.value.raw_data.size()));
                    if (write_status != ERROR_SUCCESS) {
                        RegCloseKey(restore_key);
                        LogRegistryFailure(
                            L"AttachSecurity.RestoreBaselineValues.Write",
                            endpoint_id, item.name, write_status);
                        return false;
                    }
                }
                RegCloseKey(restore_key);

                device::EndpointRegistryTreeSnapshot restored_tree;
                if (!CaptureFxRegistryTree(endpoint_id, &restored_tree) ||
                    !restored_tree.captured) {
                    LogRegistryFailure(
                        L"AttachSecurity.RestoreBaselineValues.Verify",
                        endpoint_id, L"", ERROR_INVALID_DATA);
                    return false;
                }
                const auto restored_root = std::find_if(
                    restored_tree.fx_properties_keys.begin(),
                    restored_tree.fx_properties_keys.end(),
                    [](const device::RegistryKeyTreeSnapshot& node) {
                        return node.relative_path.empty();
                    });
                if (restored_root == restored_tree.fx_properties_keys.end() ||
                    !restored_root->values_captured ||
                    restored_root->values.size() != baseline.fx_values.size()) {
                    LogRegistryFailure(
                        L"AttachSecurity.RestoreBaselineValues.Verify",
                        endpoint_id, L"", ERROR_INVALID_DATA);
                    return false;
                }
                for (const auto& expected : baseline.fx_values) {
                    const auto actual = std::find_if(
                        restored_root->values.begin(), restored_root->values.end(),
                        [&](const device::NamedRegistryValue& value) {
                            return CompareStringOrdinal(
                                value.name.c_str(), -1, expected.name.c_str(), -1,
                                TRUE) == CSTR_EQUAL;
                        });
                    if (actual == restored_root->values.end() ||
                        actual->value.native_type != expected.value.native_type ||
                        actual->value.raw_data != expected.value.raw_data) {
                        LogRegistryFailure(
                            L"AttachSecurity.RestoreBaselineValues.Mismatch",
                            endpoint_id, expected.name, ERROR_INVALID_DATA);
                        return false;
                    }
                }
                diagnostics::WriteDiagnosticLog(
                    L"EndpointRegistry", L"AttachSecurity.FxKeyRecreatedFromBaseline",
                    L"SUCCESS", L"endpoint=" + endpoint_id +
                    L" values_restored=" +
                    std::to_wstring(restored_root->values.size()));
            } else {
                // A different component created the key between our read and
                // RegCreateKeyEx. Do not replay the baseline or replace its
                // ACL. The manager will re-read the live values after this
                // method and merge only MicBridge-owned changes.
                diagnostics::WriteDiagnosticLog(
                    L"EndpointRegistry", L"AttachSecurity.FxKeyAppearedDuringReconcile",
                    L"PRESERVED", L"endpoint=" + endpoint_id +
                    L" action=preserve_live_values_and_acl");
            }
        } else {
            // The key existed in the immutable baseline. Once an override
            // attempt begins, its independent descriptor must remain a
            // mandatory restore target, including after a partial apply failure.
            attach_fx_restore_required_ = true;
            attach_fx_override_ =
                CreateRegistrySecurityOverride(
                    RegistryRoot(), fx_path, false);
            if (!attach_fx_override_->active()) {
                log_override_failure(L"AttachSecurity.FxOverride", L"FxProperties",
                                     *attach_fx_override_);
                if (!attach_fx_override_->has_target_handle())
                    attach_fx_override_.reset();
                return false;
            }
        }
    }
    diagnostics::WriteDiagnosticLog(
        L"EndpointRegistry", L"AttachSecurity.Prepared", L"SUCCESS",
        L"endpoint=" + endpoint_id +
        L" fx_originally_existed=" +
        std::to_wstring(attach_fx_originally_existed_ ? 1 : 0));
    return true;
}

bool WindowsEndpointRegistry::AttachSecurityRestorePending() const noexcept {
    return attach_parent_override_ != nullptr || attach_fx_restore_required_;
}

bool WindowsEndpointRegistry::RestoreAttachSecurity(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline) {
    if (!attach_parent_override_) {
        LogRegistryFailure(L"AttachSecurity.RestoreParent.Missing", endpoint_id,
                           L"", ERROR_INVALID_STATE);
        return false;
    }
    if (!attach_parent_restored_) {
        if (!attach_parent_override_->RestoreToWithInheritance(
                baseline.device_key_security.self_relative_descriptor)) {
            diagnostics::WriteDiagnosticLog(
                L"EndpointRegistry", L"AttachSecurity.RestoreParent", L"FAIL",
                L"endpoint=" + endpoint_id +
                L" failure_stage=" +
                std::to_wstring(attach_parent_override_->failure_stage()) +
                L" win32=" + std::to_wstring(attach_parent_override_->error()));
            return false;
        }
        attach_parent_restored_ = true;
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"AttachSecurity.RestoreParent", L"SUCCESS",
            L"endpoint=" + endpoint_id);
    }

    if (attach_fx_restore_required_) {
        if (!attach_fx_override_) {
            std::wstring fx_path;
            if (!ResolveFxPath(endpoint_id, &fx_path)) {
                LogRegistryFailure(L"AttachSecurity.RestoreFx.ResolvePath",
                                   endpoint_id, L"", ERROR_INVALID_NAME);
                return false;
            }
            // The initial constructor may have failed before opening the child.
            // Reopen it only now, after parent inheritance has been restored,
            // and apply the immutable descriptor through this retained handle.
            attach_fx_override_ =
                CreateRegistrySecurityOverride(
                    RegistryRoot(), fx_path, false);
            if (!attach_fx_override_->has_target_handle()) {
                diagnostics::WriteDiagnosticLog(
                    L"EndpointRegistry", L"AttachSecurity.RestoreFx.Reopen",
                    L"FAIL",
                    L"endpoint=" + endpoint_id +
                    L" failure_stage=" +
                    std::to_wstring(attach_fx_override_->failure_stage()) +
                    L" win32=" + std::to_wstring(attach_fx_override_->error()));
                attach_fx_override_.reset();
                return false;
            }
        }
        if (!attach_fx_override_->RestoreTo(
                baseline.fx_key_security.self_relative_descriptor)) {
            diagnostics::WriteDiagnosticLog(
                L"EndpointRegistry", L"AttachSecurity.RestoreFx", L"FAIL",
                L"endpoint=" + endpoint_id +
                L" failure_stage=" +
                std::to_wstring(attach_fx_override_->failure_stage()) +
                L" win32=" + std::to_wstring(attach_fx_override_->error()));
            return false;
        }
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"AttachSecurity.RestoreFx", L"SUCCESS",
            L"endpoint=" + endpoint_id);
    } else {
        // The child did not exist in the immutable baseline. Parent DACL
        // propagation must remove its inherited temporary ACE; never copy
        // the parent's descriptor onto this newly-created child.
        std::wstring fx_path;
        if (!ResolveFxPath(endpoint_id, &fx_path)) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.ResolvePath",
                               endpoint_id, L"", ERROR_INVALID_NAME);
            return false;
        }
        HKEY fx_key = nullptr;
        LONG status = RegOpenKeyExW(RegistryRoot(), fx_path.c_str(), 0,
                                    READ_CONTROL, &fx_key);
        if (status != ERROR_SUCCESS) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.Open",
                               endpoint_id, L"", status);
            return false;
        }
        DWORD bytes = 0;
        status = RegGetKeySecurity(fx_key, DACL_SECURITY_INFORMATION,
                                   nullptr, &bytes);
        std::vector<std::uint8_t> descriptor;
        if (status == ERROR_INSUFFICIENT_BUFFER && bytes > 0 && bytes <= 64 * 1024) {
            descriptor.resize(bytes);
            status = RegGetKeySecurity(fx_key, DACL_SECURITY_INFORMATION,
                reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor.data()), &bytes);
            if (status == ERROR_SUCCESS) descriptor.resize(bytes);
        }
        RegCloseKey(fx_key);
        if (status != ERROR_SUCCESS || !IsUsableDaclDescriptor(descriptor)) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.Dacl",
                endpoint_id, L"",
                status == ERROR_SUCCESS ? ERROR_INVALID_SECURITY_DESCR : status);
            return false;
        }
        PACL dacl = nullptr;
        BOOL present = FALSE, defaulted = FALSE;
        if (!GetSecurityDescriptorDacl(
                reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor.data()),
                &present, &dacl, &defaulted) || !present || !dacl) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.DaclExtract",
                               endpoint_id, L"", ERROR_INVALID_SECURITY_DESCR);
            return false;
        }
        PSID administrators = nullptr;
        if (!ConvertStringSidToSidW(L"S-1-5-32-544", &administrators)) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.AdminSid",
                               endpoint_id, L"", static_cast<LONG>(GetLastError()));
            return false;
        }
        bool temporary_ace_found = false;
        ACL_SIZE_INFORMATION info{};
        if (!GetAclInformation(dacl, &info, sizeof(info), AclSizeInformation)) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.AclInfo",
                               endpoint_id, L"",
                               static_cast<LONG>(GetLastError()));
        } else {
            for (DWORD i = 0; i < info.AceCount; ++i) {
                void* raw = nullptr;
                if (!GetAce(dacl, i, &raw)) {
                    LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.GetAce",
                                       endpoint_id, L"",
                                       static_cast<LONG>(GetLastError()));
                    continue;
                }
                auto* header = static_cast<ACE_HEADER*>(raw);
                if (header->AceType != ACCESS_ALLOWED_ACE_TYPE ||
                    (header->AceFlags & INHERITED_ACE) == 0) continue;
                auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
                if (ace->Mask == (KEY_CREATE_SUB_KEY | KEY_SET_VALUE) &&
                    EqualSid(&ace->SidStart, administrators)) {
                    temporary_ace_found = true;
                    break;
                }
            }
        }
        LocalFree(administrators);
        if (temporary_ace_found &&
            !BaselineHasTemporaryAdminGrant(
                baseline.device_key_security.self_relative_descriptor)) {
            LogRegistryFailure(L"AttachSecurity.VerifyCreatedFx.TemporaryAce",
                               endpoint_id, L"", ERROR_ACCESS_DENIED);
            return false;
        }
    }

    attach_fx_override_.reset();
    attach_parent_override_.reset();
    attach_operation_context_active_ = false;
    attach_operation_id_.clear();
    attach_fx_originally_existed_ = false;
    attach_fx_restore_required_ = false;
    attach_parent_restored_ = false;
    diagnostics::WriteDiagnosticLog(
        L"EndpointRegistry", L"AttachSecurity.Restored", L"SUCCESS",
        L"endpoint=" + endpoint_id);
    return true;
}

bool WindowsEndpointRegistry::FxKeyExists(const std::wstring& endpoint_id, bool* exists) {
    if (!exists) return false;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (g_fx_key_exists_for_testing)
        return g_fx_key_exists_for_testing(endpoint_id, exists);
#endif
    *exists = false;
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) return false;
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(RegistryRoot(), path.c_str(), 0, KEY_READ, &key);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return true;
    if (status != ERROR_SUCCESS) return false;
    RegCloseKey(key);
    *exists = true;
    return true;
}

bool WindowsEndpointRegistry::CaptureKeySecurity(const std::wstring& endpoint_id,
    bool fx_key, device::RegistryKeySecuritySnapshot* snapshot) {
    if (!snapshot) return false;
    *snapshot = {};
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) return false;
    if (!fx_key) {
        const size_t slash = path.find_last_of(L'\\');
        if (slash == std::wstring::npos) return false;
        path.resize(slash);
    }

    HKEY key = nullptr;
    const LONG open_status = RegOpenKeyExW(RegistryRoot(), path.c_str(), 0,
                                           READ_CONTROL, &key);
    if (fx_key && (open_status == ERROR_FILE_NOT_FOUND ||
                   open_status == ERROR_PATH_NOT_FOUND)) {
        snapshot->captured = true;
        return true;
    }
    if (open_status != ERROR_SUCCESS) {
        LogRegistryFailure(L"CaptureSecurity.Open", endpoint_id, L"", open_status);
        return false;
    }

    constexpr SECURITY_INFORMATION requested = OWNER_SECURITY_INFORMATION |
        GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
    DWORD bytes = 0;
    LONG status = RegGetKeySecurity(key, requested, nullptr, &bytes);
    constexpr DWORD kMaximumDescriptorBytes = 64 * 1024;
    if (status != ERROR_INSUFFICIENT_BUFFER || bytes == 0 ||
        bytes > kMaximumDescriptorBytes) {
        RegCloseKey(key);
        LogRegistryFailure(L"CaptureSecurity.Size", endpoint_id, L"",
            status == ERROR_SUCCESS ? ERROR_INVALID_DATA : status);
        return false;
    }
    std::vector<std::uint8_t> descriptor(bytes);
    status = RegGetKeySecurity(key, requested,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor.data()), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"CaptureSecurity.Read", endpoint_id, L"", status);
        return false;
    }
    descriptor.resize(bytes);
    if (!ValidateCapturedSecurityDescriptor(descriptor)) {
        LogRegistryFailure(L"CaptureSecurity.Validate", endpoint_id, L"",
                           ERROR_INVALID_SECURITY_DESCR);
        return false;
    }
    snapshot->captured = true;
    snapshot->self_relative_descriptor = std::move(descriptor);
    return true;
}

bool WindowsEndpointRegistry::ValidateSecurityDescriptor(
    const device::RegistryKeySecuritySnapshot& snapshot) {
    return snapshot.captured &&
           ValidateCapturedSecurityDescriptor(snapshot.self_relative_descriptor);
}

bool WindowsEndpointRegistry::PreflightParentSecurityRestore(
    const std::wstring& endpoint_id,
    const device::RegistryKeySecuritySnapshot& snapshot) {
    if (!ValidateSecurityDescriptor(snapshot) ||
        !IsUsableDaclDescriptor(snapshot.self_relative_descriptor)) {
        LogRegistryFailure(L"PreflightSecurity.ValidateBaseline", endpoint_id, L"",
                           ERROR_INVALID_SECURITY_DESCR);
        return false;
    }
    std::wstring fx_path;
    if (!ResolveFxPath(endpoint_id, &fx_path)) return false;
    const size_t slash = fx_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return false;
    const std::wstring parent_path = fx_path.substr(0, slash);
    DWORD error = ERROR_SUCCESS;
    if (!RegistrySecurityOverride::PreflightInheritance(
            RegistryRoot(), parent_path, &error)) {
        LogRegistryFailure(L"PreflightSecurity.Descendants", endpoint_id, L"",
                           static_cast<LONG>(error));
        return false;
    }
    return true;
}

bool WindowsEndpointRegistry::RestoreKeySecurity(
    const std::wstring& endpoint_id, bool fx_key,
    const device::RegistryKeySecuritySnapshot& snapshot) {
    if (!ValidateSecurityDescriptor(snapshot)) {
        LogRegistryFailure(L"RestoreSecurity.Validate", endpoint_id, L"",
                           ERROR_INVALID_SECURITY_DESCR);
        return false;
    }

    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) {
        LogRegistryFailure(L"RestoreSecurity.ResolvePath", endpoint_id, L"",
                           ERROR_INVALID_NAME);
        return false;
    }
    if (!fx_key) {
        const size_t slash = path.find_last_of(L'\\');
        if (slash == std::wstring::npos) return false;
        path.resize(slash);
    }

    RegistrySecurityOverride security_override(RegistryRoot(), path, !fx_key);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (security_override.has_target_handle() &&
        g_after_restore_security_handle_open_hook)
        g_after_restore_security_handle_open_hook(
            RegistryRoot(), path, security_override.target_handle());
#endif
    if (!security_override.active()) {
        LogRegistryFailure(L"RestoreSecurity.Override", endpoint_id, L"",
                           static_cast<LONG>(security_override.error()));
        return false;
    }
    const bool restored = fx_key
        ? security_override.RestoreTo(snapshot.self_relative_descriptor)
        : security_override.RestoreToWithInheritance(
              snapshot.self_relative_descriptor);
    if (!restored) {
        LogRegistryFailure(L"RestoreSecurity.ApplyAndVerify", endpoint_id, L"",
                           static_cast<LONG>(security_override.error()));
        return false;
    }
    return true;
}

bool WindowsEndpointRegistry::CaptureFxRegistryTree(
    const std::wstring& endpoint_id,
    device::EndpointRegistryTreeSnapshot* snapshot) {
    if (!snapshot) return false;
    *snapshot = {};
    std::wstring fx_path;
    if (!ResolveFxPath(endpoint_id, &fx_path)) return false;
    const size_t slash = fx_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return false;
    const std::wstring parent_path = fx_path.substr(0, slash);

    // Keep the endpoint-parent handle alive while opening and traversing the
    // FxProperties child. Every descendant is then opened relative to its
    // retained parent handle, never by rebuilding an HKLM absolute path.
    HKEY parent = nullptr;
    LONG status = RegOpenKeyExW(RegistryRoot(), parent_path.c_str(), 0,
        KEY_ENUMERATE_SUB_KEYS | READ_CONTROL, &parent);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"CaptureRegistryTree.OpenParent", endpoint_id,
                           L"", status);
        return false;
    }
    HKEY fx = nullptr;
    status = RegOpenKeyExW(parent, kFxSubkey, 0,
        KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS | READ_CONTROL, &fx);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
        RegCloseKey(parent);
        snapshot->captured = true;
        return true;
    }
    if (status != ERROR_SUCCESS) {
        RegCloseKey(parent);
        LogRegistryFailure(L"CaptureRegistryTree.OpenFx", endpoint_id,
                           L"", status);
        return false;
    }

    RegistryTreeCaptureBudget budget;
    const bool captured = CaptureRegistryTreeNode(
        fx, L"", endpoint_id, snapshot, &budget, 0);
    RegCloseKey(fx);
    RegCloseKey(parent);
    if (!captured) {
        *snapshot = {};
        LogRegistryFailure(L"CaptureRegistryTree.Capture", endpoint_id,
                           L"", ERROR_INVALID_DATA);
        return false;
    }
    snapshot->captured = true;
    return true;
}

bool WindowsEndpointTemporaryKeyLease::PopulateAndValidate(
    const device::EndpointRegistryTreeSnapshot& snapshot) {
    if (!temporary_ || !marker_ || !snapshot.captured ||
        snapshot.fx_properties_keys.empty()) return false;
    std::map<std::wstring, HKEY> handles; handles.emplace(L"", temporary_);
    const device::RegistryKeyTreeSnapshot* root = nullptr;
    for (const auto& node : snapshot.fx_properties_keys) {
        if (!node.exists || !node.values_captured || !node.security.captured ||
            !ValidateCapturedSecurityDescriptor(node.security.self_relative_descriptor))
            return false;
        if (node.relative_path.empty()) {
            if (root) return false;
            root = &node; continue;
        }
        if (node.relative_path.front() == L'\\' ||
            node.relative_path.back() == L'\\') return false;
        const size_t split = node.relative_path.find_last_of(L'\\');
        const std::wstring parent_path = split == std::wstring::npos ? L"" :
            node.relative_path.substr(0, split);
        const std::wstring child_name = split == std::wstring::npos ?
            node.relative_path : node.relative_path.substr(split + 1);
        const auto parent = handles.find(parent_path);
        if (parent == handles.end() || child_name.empty() ||
            handles.find(node.relative_path) != handles.end()) return false;
        HKEY child = nullptr;
        LONG status = RegOpenKeyExW(parent->second, child_name.c_str(), 0,
            KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_ENUMERATE_SUB_KEYS |
            KEY_CREATE_SUB_KEY | READ_CONTROL | WRITE_DAC | WRITE_OWNER, &child);
        if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
            if (published_) {
                for (const auto& item : handles)
                    if (!item.first.empty()) RegCloseKey(item.second);
                return false;
            }
            DWORD disposition = 0;
            status = RegCreateKeyExW(parent->second, child_name.c_str(), 0,
                const_cast<wchar_t*>(node.class_name.c_str()), REG_OPTION_NON_VOLATILE,
                KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_ENUMERATE_SUB_KEYS |
                KEY_CREATE_SUB_KEY | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
                nullptr, &child, &disposition);
        }
        if (status != ERROR_SUCCESS || !child) return false;
        std::wstring actual_class;
        if (!ReadKeyClass(child, &actual_class) || actual_class != node.class_name) {
            RegCloseKey(child); return false;
        }
        handles.emplace(node.relative_path, child);
    }
    std::wstring root_class;
    if (!root || !ReadKeyClass(temporary_, &root_class) ||
        root_class != root->class_name) return false;
    size_t value_index = 0;
    for (const auto& node : snapshot.fx_properties_keys) {
        const auto key = handles.find(node.relative_path);
        if (key == handles.end()) return false;
        for (const auto& value : node.values) {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            if (g_before_temporary_value_write_hook &&
                !g_before_temporary_value_write_hook(value_index)) {
                for (const auto& item : handles)
                    if (!item.first.empty()) RegCloseKey(item.second);
                return false;
            }
#endif
            ++value_index;
            DWORD type = 0, bytes = 0;
            LONG status = RegQueryValueExW(key->second, value.name.c_str(),
                nullptr, &type, nullptr, &bytes);
            if (status == ERROR_SUCCESS) {
                std::vector<BYTE> current(bytes);
                status = RegQueryValueExW(key->second, value.name.c_str(),
                    nullptr, &type, current.empty() ? nullptr : current.data(), &bytes);
                if (status != ERROR_SUCCESS || type != value.value.native_type ||
                    bytes != value.value.raw_data.size() ||
                    !std::equal(value.value.raw_data.begin(), value.value.raw_data.end(),
                                current.begin())) {
                    for (const auto& item : handles)
                        if (!item.first.empty()) RegCloseKey(item.second);
                    return false;
                }
            } else if (status == ERROR_FILE_NOT_FOUND) {
                if (published_ || value.value.raw_data.size() > MAXDWORD ||
                    RegSetValueExW(key->second, value.name.c_str(), 0,
                        value.value.native_type,
                        value.value.raw_data.empty() ? nullptr : value.value.raw_data.data(),
                        static_cast<DWORD>(value.value.raw_data.size())) != ERROR_SUCCESS) {
                    for (const auto& item : handles)
                        if (!item.first.empty()) RegCloseKey(item.second);
                    return false;
                }
            } else {
                for (const auto& item : handles)
                    if (!item.first.empty()) RegCloseKey(item.second);
                return false;
            }
        }
    }
    constexpr SECURITY_INFORMATION security = OWNER_SECURITY_INFORMATION |
        GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
    for (auto node = snapshot.fx_properties_keys.rbegin();
         node != snapshot.fx_properties_keys.rend(); ++node) {
        const auto key = handles.find(node->relative_path);
        if (key == handles.end() ||
            (!published_ && RegSetKeySecurity(key->second, security,
                reinterpret_cast<PSECURITY_DESCRIPTOR>(
                    const_cast<std::uint8_t*>(
                        node->security.self_relative_descriptor.data()))) != ERROR_SUCCESS)) {
            for (const auto& item : handles)
                if (!item.first.empty()) RegCloseKey(item.second);
            return false;
        }
    }
    const bool valid = ValidateTemporarySnapshot(handles, snapshot);
    population_validated_ = valid;
    for (const auto& item : handles)
        if (!item.first.empty()) RegCloseKey(item.second);
    return valid;
}

bool WindowsEndpointTemporaryKeyLease::PopulateAndValidate(
    const device::EndpointBaselineRestoreImage& image) {
    if (!temporary_ || !marker_ || image.fx_key_class.empty() ||
        !image.fx_key_security.captured ||
        !ValidateCapturedSecurityDescriptor(
            image.fx_key_security.self_relative_descriptor) ||
        expected_class_ != image.fx_key_class)
        return false;

    struct ExpectedValue {
        const wchar_t* name;
        const std::optional<device::RegistryValue>* value;
    };
    const ExpectedValue expected[] = {
        {device::kFxAssociationValue, &image.association},
        {device::kCompositeFxValue, &image.composite_fx}
    };

    std::wstring actual_class;
    if (!ReadKeyClass(temporary_, &actual_class) ||
        actual_class != image.fx_key_class)
        return false;

    DWORD subkeys = 0, value_count = 0, max_value_name = 0;
    DWORD max_value_data = 0;
    LONG status = RegQueryInfoKeyW(
        temporary_, nullptr, nullptr, nullptr, &subkeys, nullptr, nullptr,
        &value_count, &max_value_name, &max_value_data, nullptr, nullptr);
    if (status != ERROR_SUCCESS || subkeys != 0 ||
        value_count > 2)
        return false;

    size_t expected_count = 0;
    for (const auto& item : expected)
        if (item.value->has_value()) ++expected_count;
    if (value_count > expected_count) return false;

    size_t value_index = 0;
    for (const auto& item : expected) {
        if (!item.value->has_value()) continue;
        const auto& value = item.value->value();
        if (value.raw_data.size() > MAXDWORD) return false;
        if (value.raw_data.size() > 1024 * 1024) return false;

        DWORD current_type = 0, current_bytes = 0;
        status = RegQueryValueExW(
            temporary_, item.name, nullptr, &current_type, nullptr, &current_bytes);
        if (status == ERROR_FILE_NOT_FOUND) {
            if (published_) return false;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            if (g_before_temporary_value_write_hook &&
                !g_before_temporary_value_write_hook(value_index++))
                return false;
#else
            ++value_index;
#endif
            status = RegSetValueExW(
                temporary_, item.name, 0, value.native_type,
                value.raw_data.empty() ? nullptr : value.raw_data.data(),
                static_cast<DWORD>(value.raw_data.size()));
            if (status != ERROR_SUCCESS) return false;
            current_type = 0;
            current_bytes = 0;
            status = RegQueryValueExW(
                temporary_, item.name, nullptr, &current_type,
                nullptr, &current_bytes);
        } else {
            ++value_index;
        }
        if (status != ERROR_SUCCESS || current_bytes > 1024 * 1024)
            return false;
        std::vector<BYTE> current(current_bytes);
        status = RegQueryValueExW(
            temporary_, item.name, nullptr, &current_type,
            current.empty() ? nullptr : current.data(), &current_bytes);
        if (status != ERROR_SUCCESS || current_type != value.native_type ||
            current_bytes != value.raw_data.size() ||
            !std::equal(value.raw_data.begin(), value.raw_data.end(),
                        current.begin()))
            return false;
    }

    // The reconstruction image is intentionally limited to the two managed
    // root values. Refuse unexpected values/subkeys instead of deleting or
    // overwriting data that may not belong to this transaction.
    DWORD final_subkeys = 0, final_values = 0;
    status = RegQueryInfoKeyW(
        temporary_, nullptr, nullptr, nullptr, &final_subkeys, nullptr, nullptr,
        &final_values, nullptr, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS || final_subkeys != 0 ||
        final_values != expected_count)
        return false;
    DWORD max_name = 0;
    status = RegQueryInfoKeyW(
        temporary_, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
        nullptr, &max_name, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS) return false;
    std::vector<wchar_t> name(static_cast<size_t>(max_name) + 2, L'\\0');
    for (DWORD index = 0; index < final_values; ++index) {
        DWORD chars = static_cast<DWORD>(name.size());
        DWORD type = 0;
        status = RegEnumValueW(
            temporary_, index, name.data(), &chars, nullptr, &type, nullptr, nullptr);
        if (status != ERROR_SUCCESS) return false;
        bool matched = false;
        for (const auto& item : expected) {
            if (item.value->has_value() && SameRegistryName(
                    std::wstring(name.data(), chars), item.name)) {
                matched = true;
                break;
            }
        }
        if (!matched) return false;
    }

    constexpr SECURITY_INFORMATION requested = OWNER_SECURITY_INFORMATION |
        GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
    if (!published_ && RegSetKeySecurity(
            temporary_, requested,
            reinterpret_cast<PSECURITY_DESCRIPTOR>(
                const_cast<std::uint8_t*>(
                    image.fx_key_security.self_relative_descriptor.data()))) !=
                ERROR_SUCCESS)
        return false;

    DWORD security_bytes = 0;
    status = RegGetKeySecurity(temporary_, requested, nullptr, &security_bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || security_bytes == 0 ||
        security_bytes > 64 * 1024)
        return false;
    std::vector<std::uint8_t> actual_security(security_bytes);
    status = RegGetKeySecurity(
        temporary_, requested,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(actual_security.data()),
        &security_bytes);
    if (status != ERROR_SUCCESS) return false;
    actual_security.resize(security_bytes);
    if (!SameRegistrySecurityDescriptor(
            actual_security, image.fx_key_security.self_relative_descriptor))
        return false;

    population_validated_ = true;
    return true;
}

bool WindowsEndpointTemporaryKeyLease::PublishToBaselineKey() {
    if (!temporary_ || !marker_ || !population_validated_ ||
        endpoint_id_.empty() || operation_id_.empty() || expected_class_.empty())
        return false;
    if (published_) return true;
    const LONG status = PublishValidatedTemporaryKeyHandleForOperation(
        temporary_, marker_, endpoint_id_, operation_id_, expected_class_, L"FxProperties");
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.PublishValidatedBaselineTemporaryKey",
                           endpoint_id_, L"FxProperties", status);
        return false;
    }
    published_ = true;
    return true;
}

bool WindowsEndpointRegistry::OpenValidatedBaselineTemporaryKey(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline,
    const device::EndpointOperationIntent& intent,
    std::unique_ptr<device::IEndpointTemporaryKeyLease>* lease) {
    if (lease) lease->reset();
    if (!lease || endpoint_id.empty() || intent.endpoint_id != endpoint_id ||
        intent.operation_id.size() != 38 ||
        intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id ||
        (intent.kind != device::EndpointOperationKind::Attach &&
         intent.kind != device::EndpointOperationKind::Detach) ||
        (intent.stage != device::EndpointOperationStage::TemporaryKeyCreated &&
         intent.stage != device::EndpointOperationStage::TemporaryKeyValidated &&
         intent.stage != device::EndpointOperationStage::TemporaryKeyPublished &&
         intent.stage != device::EndpointOperationStage::BaselineKeyRestored) ||
        !baseline.fx_key_existed || !baseline.registry_tree.captured)
        return false;

    const device::RegistryKeyTreeSnapshot* root_snapshot = nullptr;
    for (const auto& node : baseline.registry_tree.fx_properties_keys) {
        if (!node.exists || !node.values_captured || !node.security.captured ||
            node.security.self_relative_descriptor.empty())
            return false;
        if (node.relative_path.empty()) {
            if (root_snapshot) return false;
            root_snapshot = &node;
        }
    }
    if (!root_snapshot) return false;

    bool live_fx_exists = false;
    if (!FxKeyExists(endpoint_id, &live_fx_exists)) return false;
    // At TemporaryKeyCreated the final name must still be absent. At
    // TemporaryKeyValidated it may already exist if the process crashed after
    // the atomic rename but before persisting TemporaryKeyPublished.
    if (live_fx_exists &&
        intent.stage != device::EndpointOperationStage::TemporaryKeyValidated &&
        intent.stage != device::EndpointOperationStage::TemporaryKeyPublished &&
        intent.stage != device::EndpointOperationStage::BaselineKeyRestored)
        return false;
    if (!live_fx_exists &&
        intent.stage != device::EndpointOperationStage::TemporaryKeyCreated &&
        intent.stage != device::EndpointOperationStage::TemporaryKeyValidated)
        return false;

    std::wstring fx_path;
    std::wstring marker_path;
    if (!ResolveFxPath(endpoint_id, &fx_path) ||
        !ResolveFxOwnershipMarkerPath(endpoint_id, &marker_path))
        return false;
    const size_t slash = fx_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return false;
    const std::wstring target_path = live_fx_exists
        ? fx_path
        : fx_path.substr(0, slash + 1) + intent.temporary_key_name;

    HKEY temporary_handle = nullptr;
    HKEY marker_handle = nullptr;
    const LONG status = OpenValidatedOwnedTemporaryKeyForOperation(
        RegistryRoot(), target_path, marker_path, endpoint_id,
        intent.operation_id, root_snapshot->class_name,
        &temporary_handle, &marker_handle);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.OpenValidatedBaselineTemporaryKey",
                           endpoint_id, target_path, status);
        return false;
    }

    lease->reset(new WindowsEndpointTemporaryKeyLease(
        temporary_handle, marker_handle, endpoint_id, intent.operation_id,
        root_snapshot->class_name, live_fx_exists));
    return true;
}

bool WindowsEndpointRegistry::OpenValidatedBaselineTemporaryKey(
    const std::wstring& endpoint_id,
    const device::EndpointBaselineRestoreImage& image,
    const device::EndpointOperationIntent& intent,
    std::unique_ptr<device::IEndpointTemporaryKeyLease>* lease) {
    device::EndpointBaseline minimal;
    return device::BuildMinimalEndpointBaseline(image, &minimal) &&
        OpenValidatedBaselineTemporaryKey(endpoint_id, minimal, intent, lease);
}

bool WindowsEndpointRegistry::RemovePublishedBaselineOwnershipMarker(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline,
    const device::EndpointOperationIntent& intent) {
    if (endpoint_id.empty() || intent.endpoint_id != endpoint_id ||
        intent.operation_id.size() != 38 ||
        intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id ||
        (intent.kind != device::EndpointOperationKind::Attach &&
         intent.kind != device::EndpointOperationKind::Detach) ||
        intent.stage != device::EndpointOperationStage::BaselineKeyRestored ||
        !baseline.fx_key_existed || !baseline.registry_tree.captured)
        return false;
    const device::RegistryKeyTreeSnapshot* root = nullptr;
    for (const auto& node : baseline.registry_tree.fx_properties_keys) {
        if (!node.exists || !node.values_captured || !node.security.captured ||
            node.security.self_relative_descriptor.empty())
            return false;
        if (node.relative_path.empty()) {
            if (root) return false;
            root = &node;
        }
    }
    if (!root) return false;
    std::wstring fx_path, marker_path;
    if (!ResolveFxPath(endpoint_id, &fx_path) ||
        !ResolveFxOwnershipMarkerPath(endpoint_id, &marker_path))
        return false;
    const LONG status = RemovePublishedBaselineOwnershipMarkerForOperation(
        RegistryRoot(), fx_path, marker_path, endpoint_id,
        intent.operation_id, root->class_name);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND)
        return true; // cleanup already completed after Journal retirement
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.RemovePublishedBaselineOwnershipMarker",
                           endpoint_id, marker_path, status);
        return false;
    }
    return true;
}

bool WindowsEndpointRegistry::RemovePublishedBaselineOwnershipMarker(
    const std::wstring& endpoint_id,
    const device::EndpointBaselineRestoreImage& image,
    const device::EndpointOperationIntent& intent) {
    device::EndpointBaseline minimal;
    return device::BuildMinimalEndpointBaseline(image, &minimal) &&
        RemovePublishedBaselineOwnershipMarker(endpoint_id, minimal, intent);
}

bool WindowsEndpointRegistry::CleanupOrphanedBaselineOwnershipMarker(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline,
    bool* removed) {
    if (removed) *removed = false;
    if (!removed || endpoint_id.empty() || !baseline.fx_key_existed ||
        !baseline.registry_tree.captured)
        return false;
    const device::RegistryKeyTreeSnapshot* root = nullptr;
    for (const auto& node : baseline.registry_tree.fx_properties_keys) {
        if (!node.exists || !node.values_captured || !node.security.captured ||
            node.security.self_relative_descriptor.empty())
            return false;
        if (node.relative_path.empty()) {
            if (root) return false;
            root = &node;
        }
    }
    if (!root) return false;
    std::wstring fx_path, marker_path, operation_id;
    if (!ResolveFxPath(endpoint_id, &fx_path) ||
        !ResolveFxOwnershipMarkerPath(endpoint_id, &marker_path))
        return false;
    LONG status = ReadOwnershipMarkerOperationId(
        RegistryRoot(), marker_path, endpoint_id, &operation_id);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND)
        return true;
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.ReadOrphanOwnershipMarker",
                           endpoint_id, marker_path, status);
        return false;
    }

    HKEY target = nullptr, marker = nullptr;
    status = OpenValidatedOwnedTemporaryKeyForOperation(
        RegistryRoot(), fx_path, marker_path, endpoint_id,
        operation_id, root->class_name, &target, &marker);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.ValidateOrphanPublishedBaseline",
                           endpoint_id, fx_path, status);
        return false;
    }
    WindowsEndpointTemporaryKeyLease lease(
        target, marker, endpoint_id, operation_id, root->class_name, true);
    if (!lease.PopulateAndValidate(baseline.registry_tree)) {
        LogRegistryFailure(L"Recovery.VerifyOrphanPublishedBaseline",
                           endpoint_id, fx_path, ERROR_INVALID_DATA);
        return false;
    }
    const LONG cleanup = RemovePublishedBaselineOwnershipMarkerForOperation(
        RegistryRoot(), fx_path, marker_path, endpoint_id,
        operation_id, root->class_name);
    if (cleanup != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.CleanupOrphanOwnershipMarker",
                           endpoint_id, marker_path, cleanup);
        return false;
    }
    *removed = true;
    return true;
}

bool WindowsEndpointRegistry::CleanupOrphanedBaselineOwnershipMarker(
    const std::wstring& endpoint_id,
    const device::EndpointBaselineRestoreImage& image,
    bool* removed) {
    device::EndpointBaseline minimal;
    if (!device::BuildMinimalEndpointBaseline(image, &minimal)) {
        if (removed) *removed = false;
        return false;
    }
    return CleanupOrphanedBaselineOwnershipMarker(endpoint_id, minimal, removed);
}

bool WindowsEndpointRegistry::CreateBaselineTemporaryKey(
    const std::wstring& endpoint_id,
    const device::EndpointBaseline& baseline,
    const device::EndpointOperationIntent& intent) {
    if (endpoint_id.empty() || intent.endpoint_id != endpoint_id ||
        intent.operation_id.size() != 38 ||
        intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id ||
        (intent.kind != device::EndpointOperationKind::Attach &&
         intent.kind != device::EndpointOperationKind::Detach) ||
        intent.stage != device::EndpointOperationStage::IntentPersisted ||
        !baseline.fx_key_existed || !baseline.registry_tree.captured)
        return false;

    const device::RegistryKeyTreeSnapshot* root_snapshot = nullptr;
    for (const auto& node : baseline.registry_tree.fx_properties_keys) {
        if (!node.exists || !node.values_captured ||
            !node.security.captured ||
            node.security.self_relative_descriptor.empty())
            return false;
        if (node.relative_path.empty()) {
            if (root_snapshot) return false;
            root_snapshot = &node;
        }
    }
    if (!root_snapshot) return false;

    bool live_fx_exists = false;
    if (!FxKeyExists(endpoint_id, &live_fx_exists) || live_fx_exists)
        return false;

    std::wstring fx_path;
    std::wstring marker_path;
    if (!ResolveFxPath(endpoint_id, &fx_path) ||
        !ResolveFxOwnershipMarkerPath(endpoint_id, &marker_path))
        return false;
    const size_t slash = fx_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return false;
    const std::wstring temporary_path =
        fx_path.substr(0, slash + 1) + intent.temporary_key_name;

    // Crash may occur after the temporary key and marker are committed but
    // before Journal advances from IntentPersisted. Reopen only the exact
    // pair whose marker, EndpointId, OperationId and original Class validate.
    HKEY existing_temporary = nullptr;
    HKEY existing_marker = nullptr;
    const LONG temporary_open = RegOpenKeyExW(
        RegistryRoot(), temporary_path.c_str(), 0, KEY_QUERY_VALUE,
        &existing_temporary);
    const LONG marker_open = RegOpenKeyExW(
        RegistryRoot(), marker_path.c_str(), 0, KEY_QUERY_VALUE,
        &existing_marker);
    if (existing_temporary) RegCloseKey(existing_temporary);
    if (existing_marker) RegCloseKey(existing_marker);

    if (temporary_open == ERROR_SUCCESS || marker_open == ERROR_SUCCESS) {
        if (temporary_open != ERROR_SUCCESS || marker_open != ERROR_SUCCESS) {
            LogRegistryFailure(L"Recovery.CreateBaselineTemporaryKey.ExistingPair",
                               endpoint_id, temporary_path, ERROR_INVALID_DATA);
            return false;
        }
        HKEY validated_temporary = nullptr;
        HKEY validated_marker = nullptr;
        const LONG validate_status = OpenValidatedOwnedTemporaryKeyForOperation(
            RegistryRoot(), temporary_path, marker_path, endpoint_id,
            intent.operation_id, root_snapshot->class_name,
            &validated_temporary, &validated_marker);
        if (validated_temporary) RegCloseKey(validated_temporary);
        if (validated_marker) RegCloseKey(validated_marker);
        if (validate_status != ERROR_SUCCESS) {
            LogRegistryFailure(L"Recovery.CreateBaselineTemporaryKey.Reopen",
                               endpoint_id, temporary_path, validate_status);
            return false;
        }
        return true;
    }
    if ((temporary_open != ERROR_FILE_NOT_FOUND &&
         temporary_open != ERROR_PATH_NOT_FOUND) ||
        (marker_open != ERROR_FILE_NOT_FOUND &&
         marker_open != ERROR_PATH_NOT_FOUND)) {
        LogRegistryFailure(L"Recovery.CreateBaselineTemporaryKey.Probe",
                           endpoint_id, temporary_path,
                           temporary_open != ERROR_FILE_NOT_FOUND
                               ? temporary_open : marker_open);
        return false;
    }

    // Both names are absent: create the pair bound to the durable OperationId.
    HKEY temporary_handle = nullptr;
    const LONG status =
        CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
            RegistryRoot(), temporary_path, marker_path, endpoint_id,
            intent.operation_id, root_snapshot->class_name,
            &temporary_handle);
    if (temporary_handle) RegCloseKey(temporary_handle);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"Recovery.CreateBaselineTemporaryKey",
                           endpoint_id, temporary_path, status);
        return false;
    }
    return true;
}

bool WindowsEndpointRegistry::CreateBaselineTemporaryKey(
    const std::wstring& endpoint_id,
    const device::EndpointBaselineRestoreImage& image,
    const device::EndpointOperationIntent& intent) {
    device::EndpointBaseline minimal;
    return device::BuildMinimalEndpointBaseline(image, &minimal) &&
        CreateBaselineTemporaryKey(endpoint_id, minimal, intent);
}

bool WindowsEndpointRegistry::ReadValue(const std::wstring& endpoint_id,
    const std::wstring& value_name, std::optional<device::RegistryValue>* value) {
    if (!value) return false;
    value->reset();

    HKEY key = nullptr;
    bool borrowed_handle = false;
    if (attach_fx_override_) {
        key = attach_fx_override_->target_handle();
        borrowed_handle = key != nullptr;
    }
    LONG open_status = ERROR_SUCCESS;
    if (!key) open_status = OpenFxKey(endpoint_id, KEY_QUERY_VALUE, &key);
    if (open_status != ERROR_SUCCESS) {
        bool exists = false;
        if ((open_status == ERROR_FILE_NOT_FOUND ||
             open_status == ERROR_PATH_NOT_FOUND) &&
            FxKeyExists(endpoint_id, &exists) && !exists)
            return true;
        LogRegistryFailure(L"ReadValue.Open", endpoint_id, value_name, open_status);
        return false;
    }

    const bool result = ReadRegistryValueFromHandle(
        key, endpoint_id, value_name, value);
    if (!borrowed_handle) RegCloseKey(key);
    return result;
}

bool WindowsEndpointRegistry::WriteValue(const std::wstring& endpoint_id,
    const std::wstring& value_name, const device::RegistryValue& value) {
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) {
        LogRegistryFailure(L"WriteValue.ResolvePath", endpoint_id, value_name, ERROR_INVALID_NAME);
        return false;
    }

    const auto describe = [](const device::RegistryValue& item) {
        if (item.kind == device::RegistryValueKind::String)
            return std::wstring(L"REG_SZ[") + item.string_value + L"]";
        std::wstring result = L"REG_MULTI_SZ[";
        for (size_t i = 0; i < item.multi_string_value.size(); ++i) {
            if (i) result += L" | ";
            result += item.multi_string_value[i];
        }
        if (item.kind == device::RegistryValueKind::MultiString)
            return result + L"]";
        return L"REG_RAW(type=" + std::to_wstring(item.native_type) +
            L", bytes=" + std::to_wstring(item.raw_data.size()) + L")";
    };

    std::optional<device::RegistryValue> previous;
    const bool previous_read = ReadValue(endpoint_id, value_name, &previous);
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.Request", L"INFO",
        L"path=HKLM\\" + path + L" value=" + value_name +
        L" previousReadable=" + (previous_read ? L"1" : L"0") +
        L" previous=" + (previous ? describe(*previous) : L"(absent-or-unreadable)") +
        L" desired=" + describe(value));

    HKEY key = nullptr;
    bool borrowed_handle = false;
    if (attach_fx_override_) {
        key = attach_fx_override_->target_handle();
        borrowed_handle = key != nullptr;
    }
    LONG openStatus = key ? ERROR_SUCCESS
                          : OpenFxKey(endpoint_id, KEY_SET_VALUE, &key);
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.OpenExisting",
        openStatus == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        L"path=HKLM\\" + path + L" access=KEY_SET_VALUE win32=" +
        std::to_wstring(openStatus));

    if (openStatus != ERROR_SUCCESS) {
        HKEY probe = nullptr;
        const LONG readProbe = RegOpenKeyExW(RegistryRoot(), path.c_str(), 0, KEY_READ, &probe);
        if (probe) RegCloseKey(probe);
        diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.ProbeRead",
            readProbe == ERROR_SUCCESS ? L"EXISTS_READABLE" :
                ((readProbe == ERROR_FILE_NOT_FOUND || readProbe == ERROR_PATH_NOT_FOUND)
                    ? L"NOT_FOUND" : L"UNAVAILABLE"),
            L"path=HKLM\\" + path + L" access=KEY_READ win32=" +
            std::to_wstring(readProbe));

        const size_t slash = path.find_last_of(L'\\');
        if (slash != std::wstring::npos) {
            const std::wstring parentPath = path.substr(0, slash);
            HKEY parent = nullptr;
            const LONG parentProbe = RegOpenKeyExW(RegistryRoot(), parentPath.c_str(),
                0, KEY_READ, &parent);
            if (parent) RegCloseKey(parent);
            diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.ProbeParentRead",
                parentProbe == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
                L"path=HKLM\\" + parentPath + L" access=KEY_READ win32=" +
                std::to_wstring(parentProbe));
        }

        if (readProbe == ERROR_SUCCESS) {
            diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.CreateRefused",
                L"FAIL", L"FxProperties exists but is not writable; refusing to recreate it");
            return false;
        }
        if (readProbe != ERROR_FILE_NOT_FOUND && readProbe != ERROR_PATH_NOT_FOUND) {
            diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.CreateRefused",
                L"FAIL", L"FxProperties existence could not be established; win32=" +
                std::to_wstring(readProbe));
            return false;
        }
        std::wstring marker_path;
        if (!ResolveFxOwnershipMarkerPath(endpoint_id, &marker_path)) {
            LogRegistryFailure(L"WriteValue.ResolveOwnershipMarker", endpoint_id,
                               value_name, ERROR_INVALID_NAME);
            return false;
        }
        std::wstring operation_id;
        if (attach_operation_context_active_) {
            if (attach_operation_id_.empty()) {
                LogRegistryFailure(L"WriteValue.MissingJournalOperationId",
                                   endpoint_id, value_name, ERROR_INVALID_DATA);
                return false;
            }
            operation_id = attach_operation_id_;
            openStatus = CreateOwnedFxKeyForWriteForOperation(
                RegistryRoot(), path, marker_path, endpoint_id,
                attach_fx_originally_existed_, attach_operation_id_, &key);
        } else {
            openStatus = CreateOwnedFxKeyForWrite(
                RegistryRoot(), path, marker_path, endpoint_id,
                attach_fx_originally_existed_, &operation_id, &key);
        }
        if (openStatus == ERROR_ACCESS_DENIED && attach_fx_originally_existed_) {
            diagnostics::WriteDiagnosticLog(
                L"EndpointRegistry", L"WriteValue.BaselineFxRecreationRefused",
                L"FAIL",
                L"endpoint=" + endpoint_id +
                L" action=refuse_owned_recreation_of_baseline_key");
        }
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"WriteValue.CreateOwnedFxKey",
            openStatus == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
            L"path=HKLM\\" + path + L" marker=HKLM\\" + marker_path +
            L" operation=" + operation_id +
            L" win32=" + std::to_wstring(openStatus));
        if (openStatus != ERROR_SUCCESS) return false;

        if (!key) {
            LogRegistryFailure(L"WriteValue.CreatedFxKeyHandle", endpoint_id,
                               value_name, ERROR_INVALID_HANDLE);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            std::fprintf(stderr, "[WriteValue] stage=CreatedHandle win32=%ld handle=%p\\n",
                         static_cast<long>(ERROR_INVALID_HANDLE), key);
            std::fflush(stderr);
#endif
            return false;
        }
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        std::fprintf(stderr, "[WriteValue] stage=CreatedHandle win32=0 handle=%p\\n", key);
        std::fflush(stderr);
#endif
    }

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (!borrowed_handle && g_before_owned_fx_value_write_hook) {
        auto hook = g_before_owned_fx_value_write_hook;
        g_before_owned_fx_value_write_hook = nullptr;
        hook(RegistryRoot(), path);
    }
#endif
    LONG status = ERROR_INVALID_DATA;
    if (value.kind == device::RegistryValueKind::Raw) {
        if (value.raw_data.size() <= (std::numeric_limits<DWORD>::max)())
            status = RegSetValueExW(key, value_name.c_str(), 0, value.native_type,
                value.raw_data.empty() ? nullptr : value.raw_data.data(),
                static_cast<DWORD>(value.raw_data.size()));
    } else if (value.kind == device::RegistryValueKind::String &&
               value.native_type == REG_SZ && !value.raw_data.empty()) {
        if (value.raw_data.size() <= (std::numeric_limits<DWORD>::max)())
            status = RegSetValueExW(key, value_name.c_str(), 0, REG_SZ,
                value.raw_data.data(), static_cast<DWORD>(value.raw_data.size()));
    } else if (value.kind == device::RegistryValueKind::String) {
        size_t count = value.string_value.size() + 1;
        if (count <= (std::numeric_limits<DWORD>::max)() / sizeof(wchar_t))
            status = RegSetValueExW(key, value_name.c_str(), 0, REG_SZ,
                reinterpret_cast<const BYTE*>(value.string_value.c_str()),
                static_cast<DWORD>(count * sizeof(wchar_t)));
    } else if (value.kind == device::RegistryValueKind::MultiString) {
        if (value.native_type != 0 && value.native_type != REG_MULTI_SZ) {
            status = ERROR_INVALID_DATATYPE;
        } else if (!value.raw_data.empty() &&
                   value.raw_data.size() <= (std::numeric_limits<DWORD>::max)()) {
            // An unchanged baseline MULTI_SZ keeps its exact original bytes.
            // The binding manager clears raw_data whenever it edits the list,
            // which deliberately selects canonical re-encoding below.
            status = RegSetValueExW(key, value_name.c_str(), 0, REG_MULTI_SZ,
                value.raw_data.data(), static_cast<DWORD>(value.raw_data.size()));
        } else {
            std::vector<wchar_t> data;
            for (const auto& item : value.multi_string_value) {
                data.insert(data.end(), item.begin(), item.end());
                data.push_back(L'\0');
            }
            data.push_back(L'\0');
            if (data.size() == 1) data.push_back(L'\0');
            if (data.size() <= (std::numeric_limits<DWORD>::max)() / sizeof(wchar_t))
                status = RegSetValueExW(key, value_name.c_str(), 0, REG_MULTI_SZ,
                    reinterpret_cast<const BYTE*>(data.data()),
                    static_cast<DWORD>(data.size() * sizeof(wchar_t)));
        }
    } else if (value.raw_data.size() <= (std::numeric_limits<DWORD>::max)()) {
        status = RegSetValueExW(key, value_name.c_str(), 0, value.native_type,
            value.raw_data.empty() ? nullptr : value.raw_data.data(),
            static_cast<DWORD>(value.raw_data.size()));
    }
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    std::fprintf(stderr, "[WriteValue] stage=RegSetValue win32=%ld handle=%p borrowed=%u\\n",
                 static_cast<long>(status), key, borrowed_handle ? 1u : 0u);
    std::fflush(stderr);
#endif
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.Set",
        status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        L"path=HKLM\\" + path + L" value=" + value_name +
        L" desired=" + describe(value) + L" win32=" + std::to_wstring(status));

    bool readBack = false;
    bool matches = false;
    if (status == ERROR_SUCCESS) {
        std::optional<device::RegistryValue> observed;
        readBack = ReadRegistryValueFromHandle(
            key, endpoint_id, value_name, &observed);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        std::fprintf(stderr, "[WriteValue] stage=ReadBack readable=%u observed=%u handle=%p\\n",
                     readBack ? 1u : 0u, observed ? 1u : 0u, key);
        std::fflush(stderr);
#endif
        const DWORD expected_type =
            value.kind == device::RegistryValueKind::Raw ? value.native_type :
            value.kind == device::RegistryValueKind::String ? REG_SZ : REG_MULTI_SZ;
        matches = readBack && observed &&
            observed->kind == value.kind &&
            observed->native_type == expected_type &&
            (value.kind == device::RegistryValueKind::String
                ? observed->string_value == value.string_value &&
                  (value.raw_data.empty() || observed->raw_data == value.raw_data)
                : value.kind == device::RegistryValueKind::MultiString
                    ? observed->multi_string_value == value.multi_string_value &&
                      (value.raw_data.empty() || observed->raw_data == value.raw_data)
                    : observed->raw_data == value.raw_data);
        diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.ReadBack",
            matches ? L"VERIFIED" : L"UNVERIFIED",
            L"path=HKLM\\" + path + L" value=" + value_name +
            L" readable=" + (readBack ? L"1" : L"0") +
            L" observed=" + (observed ? describe(*observed) : L"(absent-or-unreadable)"));
    }
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    std::fprintf(stderr, "[WriteValue] stage=Return win32=%ld readable=%u matches=%u\\n",
                 static_cast<long>(status), readBack ? 1u : 0u, matches ? 1u : 0u);
    std::fflush(stderr);
#endif
    if (!borrowed_handle && key) RegCloseKey(key);
    return status == ERROR_SUCCESS && readBack && matches;
}

bool WindowsEndpointRegistry::DeleteValue(const std::wstring& endpoint_id,
    const std::wstring& value_name) {
    HKEY key = nullptr;
    const LONG openStatus = OpenFxKey(endpoint_id, KEY_SET_VALUE, &key);
    if (openStatus != ERROR_SUCCESS) {
        bool exists = false;
        if ((openStatus == ERROR_FILE_NOT_FOUND || openStatus == ERROR_PATH_NOT_FOUND) &&
            FxKeyExists(endpoint_id, &exists) && !exists) return true;
        LogRegistryFailure(L"DeleteValue.Open", endpoint_id, value_name, openStatus);
        return false;
    }
    LONG status = RegDeleteValueW(key, value_name.c_str());
    RegCloseKey(key);
    if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND)
        LogRegistryFailure(L"DeleteValue.Delete", endpoint_id, value_name, status);
    return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
}

bool WindowsEndpointRegistry::RemoveFxKeyIfEmpty(const std::wstring& endpoint_id) {
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) {
        LogRegistryFailure(L"RemoveFxKeyIfEmpty.ResolvePath", endpoint_id, L"",
                           ERROR_INVALID_NAME);
        return false;
    }
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(RegistryRoot(), path.c_str(), 0,
                                KEY_READ, &key);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"RemoveFxKeyIfEmpty.Verify", L"ALREADY_ABSENT",
            L"endpoint=" + endpoint_id + L" path=HKLM\\" + path);
        return true;
    }
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"RemoveFxKeyIfEmpty.Open", endpoint_id, L"", status);
        return false;
    }
    DWORD subkeys = 0, values = 0;
    status = RegQueryInfoKeyW(key, nullptr, nullptr, nullptr, &subkeys, nullptr,
        nullptr, &values, nullptr, nullptr, nullptr, nullptr);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"RemoveFxKeyIfEmpty.Inspect", endpoint_id, L"", status);
        return false;
    }
    if (subkeys != 0 || values != 0) {
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"RemoveFxKeyIfEmpty.PreservedForeignContent",
            L"INCOMPLETE",
            L"endpoint=" + endpoint_id + L" path=HKLM\\" + path +
            L" remaining_values=" + std::to_wstring(values) +
            L" remaining_subkeys=" + std::to_wstring(subkeys));
        return false;
    }
    std::wstring marker_path;
    if (!ResolveFxOwnershipMarkerPath(endpoint_id, &marker_path)) {
        LogRegistryFailure(L"RemoveFxKeyIfEmpty.ResolveOwnershipMarker",
                           endpoint_id, L"", ERROR_INVALID_NAME);
        return false;
    }
    bool target_absent = false;
    status = RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        RegistryRoot(), path, marker_path, endpoint_id, &target_absent);
    if (status != ERROR_SUCCESS || !target_absent) {
        diagnostics::WriteDiagnosticLog(
            L"EndpointRegistry", L"RemoveFxKeyIfEmpty.OwnershipCheck",
            L"INCOMPLETE",
            L"endpoint=" + endpoint_id + L" path=HKLM\\" + path +
            L" marker=HKLM\\" + marker_path +
            L" target_absent=" + std::to_wstring(target_absent ? 1 : 0) +
            L" win32=" + std::to_wstring(status) +
            L" action=preserve_unverified_key_and_marker");
        return false;
    }
    diagnostics::WriteDiagnosticLog(
        L"EndpointRegistry", L"RemoveFxKeyIfEmpty.Verify", L"VERIFIED_ABSENT",
        L"endpoint=" + endpoint_id + L" path=HKLM\\" + path +
        L" ownership_marker_removed=1");
    return true;
}
} // namespace micbridge::platform::windows
