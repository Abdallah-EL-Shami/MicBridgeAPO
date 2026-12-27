#include "platform/windows/endpoint_baseline_store.h"

#include <windows.h>
#include <objbase.h>

#include <cstdlib>
#include <iostream>
#include <string>

using micbridge::device::EndpointBaseline;
using micbridge::device::RegistryValue;
using micbridge::device::RegistryValueKind;
using micbridge::platform::windows::FileEndpointBaselineStore;

namespace {
bool Check(bool condition, const char* message) {
    if (!condition) std::cerr << "FAIL: " << message << "\n";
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

bool Same(const EndpointBaseline& a, const EndpointBaseline& b) {
    if (a.fx_key_existed != b.fx_key_existed ||
        a.device_key_security.captured != b.device_key_security.captured ||
        a.device_key_security.self_relative_descriptor != b.device_key_security.self_relative_descriptor ||
        a.fx_key_security.captured != b.fx_key_security.captured ||
        a.fx_key_security.self_relative_descriptor != b.fx_key_security.self_relative_descriptor ||
        a.endpoint_effect.has_value() != b.endpoint_effect.has_value() ||
        a.association.has_value() != b.association.has_value() ||
        a.composite_fx.has_value() != b.composite_fx.has_value()) return false;
    if (a.endpoint_effect &&
        (a.endpoint_effect->kind != b.endpoint_effect->kind ||
         a.endpoint_effect->string_value != b.endpoint_effect->string_value)) return false;
    if (a.association &&
        (a.association->kind != b.association->kind ||
         a.association->string_value != b.association->string_value)) return false;
    if (a.composite_fx &&
        (a.composite_fx->kind != b.composite_fx->kind ||
         a.composite_fx->multi_string_value != b.composite_fx->multi_string_value)) return false;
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
    const std::wstring legacyEndpoint =
        L"{0.0.1.00000003}.{11111111-2222-3333-4444-555555555555}";

    EndpointBaseline original;
    original.fx_key_existed = true;
    original.device_key_security.captured = true;
    original.device_key_security.self_relative_descriptor = {0x01,0x00,0x04,0x80,0x10,0x20,0x30,0x40};
    original.fx_key_security.captured = true;
    original.fx_key_security.self_relative_descriptor = {0x01,0x00,0x04,0x80,0x50,0x60,0x70,0x80};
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

    bool ok = true;
    // Existing MBEPB001 baselines remain readable for crash recovery and
    // controlled migration; they correctly report that ACL data was not captured.
    const std::wstring legacyPath = directory + L"\\00000003_{11111111-2222-3333-4444-555555555555}.mbbase";
    const BYTE legacyBytes[] = {'M','B','E','P','B','0','0','1',0,0,0,0};
    HANDLE legacyFile = CreateFileW(legacyPath.c_str(), GENERIC_WRITE, 0, nullptr,
                                    CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    ok &= Check(legacyFile != INVALID_HANDLE_VALUE, "legacy baseline fixture creation");
    if (legacyFile != INVALID_HANDLE_VALUE) {
        DWORD written = 0;
        ok &= Check(WriteFile(legacyFile, legacyBytes, sizeof(legacyBytes), &written, nullptr) &&
                    written == sizeof(legacyBytes), "legacy baseline fixture write");
        CloseHandle(legacyFile);
    }
    {
        FileEndpointBaselineStore store(directory);
        std::optional<EndpointBaseline> legacy;
        ok &= Check(store.Load(legacyEndpoint, &legacy) && legacy.has_value(),
                    "MBEPB001 baseline remains readable");
        if (legacy) {
            ok &= Check(!legacy->device_key_security.captured && !legacy->fx_key_security.captured,
                        "legacy baseline explicitly reports missing ACL snapshot");
        }
    }
    {
        FileEndpointBaselineStore store(directory);
        std::optional<EndpointBaseline> loaded;
        ok &= Check(store.Load(endpoint, &loaded) && !loaded,
                    "missing baseline is reported as absent");
        ok &= Check(store.SaveIfAbsent(endpoint, original),
                    "first baseline save");
        ok &= Check(store.Load(endpoint, &loaded) && loaded.has_value(),
                    "saved baseline loads");
        if (loaded) ok &= Check(Same(original, *loaded),
                                "all baseline fields round-trip exactly");

        EndpointBaseline replacement;
        replacement.fx_key_existed = false;
        ok &= Check(store.SaveIfAbsent(endpoint, replacement),
                    "existing baseline save is non-destructive");
        loaded.reset();
        ok &= Check(store.Load(endpoint, &loaded) && loaded.has_value(),
                    "baseline remains loadable after duplicate save");
        if (loaded) ok &= Check(Same(original, *loaded),
                                "duplicate save did not overwrite original baseline");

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
        if (loaded) ok &= Check(Same(original, *loaded),
                                "hexadecimal endpoint baseline round-trips exactly");
    }

    DeleteFileW(legacyPath.c_str());
    DeleteFileW((directory + L"\\00000001_{11111111-2222-3333-4444-555555555555}.mbbase").c_str());
    DeleteFileW((directory + L"\\00000003_{11111111-2222-3333-4444-555555555555}.mbbase").c_str());
    DeleteFileW((directory + L"\\ABCDEF01_{11111111-2222-3333-4444-555555555555}.mbbase").c_str());
    RemoveDirectoryW(directory.c_str());
    if (!ok) return 1;
    std::cout << "PASS: per-endpoint baseline persistence, exact value/type round-trip, non-overwrite, endpoint isolation and identity validation.\n";
    return 0;
}
