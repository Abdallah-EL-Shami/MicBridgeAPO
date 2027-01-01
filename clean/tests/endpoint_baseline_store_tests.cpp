#include "platform/windows/endpoint_baseline_store.h"

#include <windows.h>
#include <sddl.h>
#include <objbase.h>

#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>

using micbridge::device::EndpointBaseline;
using micbridge::device::RegistryValue;
using micbridge::device::RegistryValueKind;
using micbridge::platform::windows::FileEndpointBaselineStore;

namespace {
bool Check(bool condition, const char* message) {
    if (!condition) std::cerr << "FAIL: " << message << "\\n";
    return condition;
}

std::wstring MakeTempDirectory() {
    wchar_t temp[MAX_PATH]{};
    if (!GetTempPathW(MAX_PATH, temp)) return {};
    GUID id{};
    if (FAILED(CoCreateGuid(&id))) return {};
    wchar_t guid[40]{};
    if (!StringFromGUID2(id, guid, 40)) return {};
    std::wstring path = std::wstring(temp) + L"MicBridgeBaseline-" + guid;
    if (!CreateDirectoryW(path.c_str(), nullptr)) return {};
    return path;
}

bool MakeValidSecurityDescriptor(const wchar_t* sddl, std::vector<BYTE>* bytes) {
    if (!sddl || !bytes) return false;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl, SDDL_REVISION_1, &descriptor, nullptr)) {
        return false;
    }

    bool valid = IsValidSecurityDescriptor(descriptor) != FALSE;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    valid = valid &&
            GetSecurityDescriptorControl(descriptor, &control, &revision) != FALSE &&
            (control & SE_SELF_RELATIVE) != 0;

    if (valid) {
        const DWORD length = GetSecurityDescriptorLength(descriptor);
        if (length == 0) {
            valid = false;
        } else {
            const BYTE* first = static_cast<const BYTE*>(descriptor);
            bytes->assign(first, first + length);
        }
    }

    LocalFree(descriptor);
    return valid && !bytes->empty();
}

bool IsValidSelfRelativeDescriptor(const std::vector<BYTE>& bytes) {
    if (bytes.empty()) return false;
    PSECURITY_DESCRIPTOR descriptor =
        reinterpret_cast<PSECURITY_DESCRIPTOR>(const_cast<BYTE*>(bytes.data()));
    if (!IsValidSecurityDescriptor(descriptor)) return false;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    return GetSecurityDescriptorControl(descriptor, &control, &revision) != FALSE &&
           (control & SE_SELF_RELATIVE) != 0;
}

bool SameValue(const RegistryValue& a, const RegistryValue& b) {
    return a.kind == b.kind && a.string_value == b.string_value &&
           a.multi_string_value == b.multi_string_value &&
           a.native_type == b.native_type && a.raw_data == b.raw_data;
}

bool SameSecurity(const micbridge::device::RegistryKeySecuritySnapshot& a,
                  const micbridge::device::RegistryKeySecuritySnapshot& b) {
    return a.captured == b.captured &&
           a.self_relative_descriptor == b.self_relative_descriptor;
}

bool SameNamedValues(const std::vector<micbridge::device::NamedRegistryValue>& a,
                     const std::vector<micbridge::device::NamedRegistryValue>& b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) {
        if (a[i].name != b[i].name || !SameValue(a[i].value, b[i].value))
            return false;
    }
    return true;
}

bool SameTree(const micbridge::device::EndpointRegistryTreeSnapshot& a,
              const micbridge::device::EndpointRegistryTreeSnapshot& b) {
    if (a.captured != b.captured ||
        a.fx_properties_keys.size() != b.fx_properties_keys.size()) return false;
    for (size_t i = 0; i < a.fx_properties_keys.size(); ++i) {
        const auto& left = a.fx_properties_keys[i];
        const auto& right = b.fx_properties_keys[i];
        if (left.relative_path != right.relative_path ||
            left.exists != right.exists || left.class_name != right.class_name ||
            !SameSecurity(left.security, right.security) ||
            left.values_captured != right.values_captured ||
            !SameNamedValues(left.values, right.values)) return false;
    }
    return true;
}

bool Same(const EndpointBaseline& a, const EndpointBaseline& b) {
    if (a.fx_key_existed != b.fx_key_existed ||
        !SameSecurity(a.device_key_security, b.device_key_security) ||
        !SameSecurity(a.fx_key_security, b.fx_key_security) ||
        a.fx_key_class != b.fx_key_class ||
        a.endpoint_effect.has_value() != b.endpoint_effect.has_value() ||
        a.association.has_value() != b.association.has_value() ||
        a.composite_fx.has_value() != b.composite_fx.has_value() ||
        a.fx_values_captured != b.fx_values_captured ||
        !SameNamedValues(a.fx_values, b.fx_values) ||
        !SameTree(a.registry_tree, b.registry_tree)) return false;
    if (a.endpoint_effect && !SameValue(*a.endpoint_effect, *b.endpoint_effect)) return false;
    if (a.association && !SameValue(*a.association, *b.association)) return false;
    if (a.composite_fx && !SameValue(*a.composite_fx, *b.composite_fx)) return false;
    return true;
}
}

int wmain() {
    const std::wstring directory = MakeTempDirectory();
    if (!Check(!directory.empty(), "temporary state directory creation")) return 1;

    const std::wstring endpoint =
        L"{0.0.1.00000001}.{11111111-2222-3333-4444-555555555555}";
    const std::wstring missingEndpoint =
        L"{0.0.1.00000002}.{11111111-2222-3333-4444-555555555555}";
    const std::wstring hexadecimalEndpoint =
        L"{0.0.1.ABCDEF01}.{11111111-2222-3333-4444-555555555555}";

    EndpointBaseline original;
    original.fx_key_existed = true;
    original.device_key_security.captured = true;
    original.fx_key_security.captured = true;
    original.fx_key_class = L"FxPropertiesRootClass";
    bool ok = true;
    ok &= Check(MakeValidSecurityDescriptor(
                    L"O:SYG:SYD:P(A;;KA;;;SY)(A;;KA;;;BA)",
                    &original.device_key_security.self_relative_descriptor),
                "valid device-key security descriptor fixture creation");
    ok &= Check(MakeValidSecurityDescriptor(
                    L"O:SYG:SYD:P(A;;KR;;;SY)(A;;KR;;;BA)",
                    &original.fx_key_security.self_relative_descriptor),
                "valid FxProperties security descriptor fixture creation");
    if (!ok) return 1;

    RegistryValue effect;
    effect.kind = RegistryValueKind::String;
    effect.string_value = L"{AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA}";
    original.endpoint_effect = effect;

    RegistryValue association;
    association.kind = RegistryValueKind::String;
    association.string_value = L"{00000000-0000-0000-0000-000000000000}";
    original.association = association;

    RegistryValue composite;
    composite.kind = RegistryValueKind::MultiString;
    composite.multi_string_value = {
        L"{11111111-1111-1111-1111-111111111111}",
        L"{22222222-2222-2222-2222-222222222222}"
    };
    original.composite_fx = composite;
    original.fx_values_captured = true;

    // Complete FxProperties inventory must round-trip exact native types and
    // payload bytes, including types not decoded into the legacy string helpers.
    RegistryValue dword;
    dword.kind = RegistryValueKind::Raw;
    dword.native_type = REG_DWORD;
    dword.raw_data = {0x78, 0x56, 0x34, 0x12};
    original.fx_values.push_back({L"VendorDword", dword});

    RegistryValue qword;
    qword.kind = RegistryValueKind::Raw;
    qword.native_type = REG_QWORD;
    qword.raw_data = {1, 2, 3, 4, 5, 6, 7, 8};
    original.fx_values.push_back({L"VendorQword", qword});

    RegistryValue binary;
    binary.kind = RegistryValueKind::Raw;
    binary.native_type = REG_BINARY;
    binary.raw_data = {0x00, 0x7F, 0x80, 0xFF};
    original.fx_values.push_back({L"VendorBinary", binary});

    RegistryValue expand;
    expand.kind = RegistryValueKind::Raw;
    expand.native_type = REG_EXPAND_SZ;
    const wchar_t expandText[] = L"%SystemRoot%";
    const BYTE* expandBytes = reinterpret_cast<const BYTE*>(expandText);
    expand.raw_data.assign(expandBytes, expandBytes + sizeof(expandText));
    original.fx_values.push_back({L"VendorExpand", expand});

    RegistryValue unknown;
    unknown.kind = RegistryValueKind::Raw;
    unknown.native_type = 0x1000;
    unknown.raw_data = {0xDE, 0xAD, 0xBE, 0xEF};
    original.fx_values.push_back({L"VendorUnknownType", unknown});

    RegistryValue exactMulti = composite;
    exactMulti.native_type = REG_MULTI_SZ;
    const wchar_t exactMultiText[] =
        L"{11111111-1111-1111-1111-111111111111}"
        L"\\0{22222222-2222-2222-2222-222222222222}\\0\\0";
    const BYTE* exactMultiBytes = reinterpret_cast<const BYTE*>(exactMultiText);
    exactMulti.raw_data.assign(exactMultiBytes, exactMultiBytes + sizeof(exactMultiText));
    original.fx_values.push_back({L"VendorMultiString", exactMulti});

    // MBEPB007 stores an explicit root Class alongside the existing tree. Include the root and a
    // nested key so the test proves paths, Class, per-key ACLs and raw values
    // survive serialization rather than only testing the legacy root list.
    original.registry_tree.captured = true;
    micbridge::device::RegistryKeyTreeSnapshot root;
    root.exists = true;
    root.relative_path.clear();
    root.class_name = L"FxPropertiesRootClass";
    root.security = original.fx_key_security;
    root.values = original.fx_values;
    root.values_captured = true;
    original.registry_tree.fx_properties_keys.push_back(root);

    micbridge::device::RegistryKeyTreeSnapshot nested;
    nested.exists = true;
    nested.relative_path = L"Vendor\\Nested";
    nested.class_name = L"VendorNestedClass";
    nested.security.captured = true;
    ok &= Check(MakeValidSecurityDescriptor(
                    L"O:SYG:SYD:P(A;;KR;;;SY)(A;;KR;;;BA)",
                    &nested.security.self_relative_descriptor),
                "valid nested-key security descriptor fixture creation");
    RegistryValue nestedBinary;
    nestedBinary.kind = RegistryValueKind::Raw;
    nestedBinary.native_type = REG_BINARY;
    nestedBinary.raw_data = {0x10, 0x20, 0x30, 0x40, 0x80};
    nested.values.push_back({L"NestedVendorData", nestedBinary});
    nested.values_captured = true;
    original.registry_tree.fx_properties_keys.push_back(std::move(nested));

    ok &= Check(IsValidSelfRelativeDescriptor(
                    original.device_key_security.self_relative_descriptor),
                "device-key fixture is a valid self-relative descriptor");
    ok &= Check(IsValidSelfRelativeDescriptor(
                    original.fx_key_security.self_relative_descriptor),
                "FxProperties fixture is a valid self-relative descriptor");

    {
        FileEndpointBaselineStore store(directory);
        std::optional<EndpointBaseline> loaded;
        ok &= Check(store.Load(endpoint, &loaded) && !loaded,
                    "missing baseline is reported as absent");
        ok &= Check(store.SaveIfAbsent(endpoint, original),
                    "first baseline save");
        ok &= Check(store.Load(endpoint, &loaded) && loaded.has_value(),
                    "saved baseline loads");
        if (loaded) {
            ok &= Check(Same(original, *loaded),
                        "all baseline fields round-trip exactly");
            ok &= Check(IsValidSelfRelativeDescriptor(
                            loaded->device_key_security.self_relative_descriptor),
                        "loaded device-key descriptor remains valid and self-relative");
            ok &= Check(IsValidSelfRelativeDescriptor(
                            loaded->fx_key_security.self_relative_descriptor),
                        "loaded FxProperties descriptor remains valid and self-relative");
        }

        EndpointBaseline replacement;
        replacement.fx_key_existed = false;
        ok &= Check(store.SaveIfAbsent(endpoint, replacement),
                    "existing baseline save is non-destructive");
        loaded.reset();
        ok &= Check(store.Load(endpoint, &loaded) && loaded.has_value(),
                    "baseline remains loadable after duplicate save");
        if (loaded) {
            ok &= Check(Same(original, *loaded),
                        "duplicate save did not overwrite original baseline");
            ok &= Check(IsValidSelfRelativeDescriptor(
                            loaded->device_key_security.self_relative_descriptor) &&
                        IsValidSelfRelativeDescriptor(
                            loaded->fx_key_security.self_relative_descriptor),
                        "descriptors remain valid after non-overwrite check");
        }

        ok &= Check(store.Load(missingEndpoint, &loaded) && !loaded,
                    "different endpoint has an independent baseline slot");
        ok &= Check(!store.SaveIfAbsent(L"not-an-endpoint-id", original),
                    "malformed endpoint identity is rejected");

        // The Windows FxProperties resolver accepts a hexadecimal instance
        // component. The baseline store must accept the same endpoint ID.
        ok &= Check(store.SaveIfAbsent(hexadecimalEndpoint, original),
                    "hexadecimal endpoint instance ID is accepted");
        loaded.reset();
        ok &= Check(store.Load(hexadecimalEndpoint, &loaded) && loaded.has_value(),
                    "hexadecimal endpoint baseline loads");
        if (loaded) {
            ok &= Check(Same(original, *loaded),
                        "hexadecimal endpoint baseline round-trips exactly");
            ok &= Check(IsValidSelfRelativeDescriptor(
                            loaded->device_key_security.self_relative_descriptor) &&
                        IsValidSelfRelativeDescriptor(
                            loaded->fx_key_security.self_relative_descriptor),
                        "hexadecimal endpoint descriptors remain valid and self-relative");
        }
    }

    DeleteFileW((directory + L"\\00000001_{11111111-2222-3333-4444-555555555555}.mbbase").c_str());
    DeleteFileW((directory + L"\\00000003_{11111111-2222-3333-4444-555555555555}.mbbase").c_str());
    DeleteFileW((directory + L"\\ABCDEF01_{11111111-2222-3333-4444-555555555555}.mbbase").c_str());
    RemoveDirectoryW(directory.c_str());
    if (!ok) return 1;
    std::cout << "PASS: MBEPB007 explicit root Class and registry-tree round-trip, per-key ACL/Class/raw-value preservation, immutable save, endpoint isolation and identity validation.\\n";
    return 0;
}
