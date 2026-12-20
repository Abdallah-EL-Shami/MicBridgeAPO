#include "platform/windows/windows_apo_registration.h"

#include <windows.h>
#include <objbase.h>
#include <iostream>
#include <string>
#include <vector>

using micbridge::platform::windows::ApoRegistrationResult;
using micbridge::platform::windows::WindowsApoRegistration;

namespace {
constexpr wchar_t kClsidPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kInprocPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\InprocServer32";
constexpr wchar_t kApoPath[] = L"SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kBaselinePath[] = L"SOFTWARE\\MicBridgeAPO\\RegistrationBaseline\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kOtherClsidPath[] = L"SOFTWARE\\Classes\\CLSID\\{11111111-2222-3333-4444-555555555555}";
constexpr wchar_t kOtherApoPath[] = L"SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{11111111-2222-3333-4444-555555555555}";

bool Check(bool value, const char* message) {
    if (!value) std::cerr << "FAIL: " << message << "\n";
    return value;
}

bool CreateKey(HKEY root, const wchar_t* path, HKEY* key) {
    DWORD disposition = 0;
    return RegCreateKeyExW(root, path, 0, nullptr, 0, KEY_ALL_ACCESS,
        nullptr, key, &disposition) == ERROR_SUCCESS;
}

bool SetString(HKEY root, const wchar_t* path, const wchar_t* name, const wchar_t* value) {
    HKEY key = nullptr;
    if (!CreateKey(root, path, &key)) return false;
    const DWORD bytes = static_cast<DWORD>((wcslen(value) + 1) * sizeof(wchar_t));
    const LONG status = RegSetValueExW(key, name, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(value), bytes);
    RegCloseKey(key);
    return status == ERROR_SUCCESS;
}

bool SetDword(HKEY root, const wchar_t* path, const wchar_t* name, DWORD value) {
    HKEY key = nullptr;
    if (!CreateKey(root, path, &key)) return false;
    const LONG status = RegSetValueExW(key, name, 0, REG_DWORD,
        reinterpret_cast<const BYTE*>(&value), sizeof(value));
    RegCloseKey(key);
    return status == ERROR_SUCCESS;
}

bool ReadDword(HKEY root, const wchar_t* path, const wchar_t* name, DWORD expected) {
    HKEY key = nullptr;
    if (RegOpenKeyExW(root, path, 0, KEY_QUERY_VALUE, &key) != ERROR_SUCCESS) return false;
    DWORD type = 0, value = 0, bytes = sizeof(value);
    const LONG status = RegQueryValueExW(key, name, nullptr, &type,
        reinterpret_cast<BYTE*>(&value), &bytes);
    RegCloseKey(key);
    return status == ERROR_SUCCESS && type == REG_DWORD &&
        bytes == sizeof(value) && value == expected;
}

bool ReadString(HKEY root, const wchar_t* path, const wchar_t* name, const wchar_t* expected) {
    HKEY key = nullptr;
    if (RegOpenKeyExW(root, path, 0, KEY_QUERY_VALUE, &key) != ERROR_SUCCESS) return false;
    DWORD type = 0, bytes = 0;
    LONG status = RegQueryValueExW(key, name, nullptr, &type, nullptr, &bytes);
    std::vector<BYTE> data(bytes);
    if (status == ERROR_SUCCESS)
        status = RegQueryValueExW(key, name, nullptr, &type, data.data(), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS || type != REG_SZ || bytes < sizeof(wchar_t)) return false;
    return std::wstring(reinterpret_cast<const wchar_t*>(data.data())) == expected;
}

bool KeyExists(HKEY root, const wchar_t* path) {
    HKEY key = nullptr;
    const LONG status = RegOpenKeyExW(root, path, 0, KEY_READ, &key);
    if (key) RegCloseKey(key);
    return status == ERROR_SUCCESS;
}

// The fixture is isolated under HKCU. Production-like cleanup remains scoped
// to MicBridge's own CLSID and APO GUID; unrelated COM registrations are not swept.
}

int wmain() {
    wchar_t id[40]{};
    const GUID testId = {0x8a6f7c21,0x54b1,0x4f19,{0x91,0x11,0x44,0x28,0x55,0x63,0x77,0x90}};
    if (!StringFromGUID2(testId, id, 40)) return 1;
    std::wstring rootPath = L"Software\\MicBridgeAPO.Tests\\";
    rootPath += id;
    HKEY testRoot = nullptr;
    if (!CreateKey(HKEY_CURRENT_USER, rootPath.c_str(), &testRoot)) return 1;

    wchar_t module[MAX_PATH]{};
    const DWORD length = GetModuleFileNameW(nullptr, module, MAX_PATH);
    bool ok = length > 0 && length < MAX_PATH;
    const std::wstring dllPath(module);
    WindowsApoRegistration registration(testRoot);

    // Pre-existing data must survive register/unregister byte-for-byte in
    // content and type, including nested keys and unrelated metadata.
    ok &= Check(SetString(testRoot, kClsidPath, nullptr, L"Vendor's prior COM name"),
                "seed pre-existing CLSID default value");
    ok &= Check(SetString(testRoot, kClsidPath, L"VendorNote", L"keep-this"),
                "seed unrelated CLSID value");
    ok &= Check(SetDword(testRoot, kClsidPath, L"VendorNumber", 0x12345678),
                "seed typed CLSID value");
    ok &= Check(SetString(testRoot,
        L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\VendorChild",
        L"Nested", L"nested-preserved"), "seed nested CLSID key");
    ok &= Check(SetString(testRoot, kApoPath, L"FriendlyName", L"Prior APO Name"),
                "seed prior APO FriendlyName");
    ok &= Check(SetDword(testRoot, kApoPath, L"VendorFlags", 0x87654321),
                "seed unrelated APO value");
    ok &= Check(SetString(testRoot, kOtherClsidPath, nullptr, L"Other COM component"),
                "seed a different CLSID outside MicBridge scope");
    ok &= Check(SetString(testRoot, kOtherApoPath, L"FriendlyName", L"Other APO component"),
                "seed a different APO GUID outside MicBridge scope");

    if (ok) ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::Success,
                        "registration succeeds in isolated HKCU test hive");
    bool registered = false;
    if (ok) ok &= Check(registration.IsRegisteredFor(dllPath, &registered) ==
                        ApoRegistrationResult::Success && registered,
                        "registered DLL path is read back");
    if (ok) ok &= Check(ReadDword(testRoot, kApoPath, L"Flags", 15),
                        "legacy APO Flags metadata is written");
    if (ok) ok &= Check(ReadDword(testRoot, kApoPath, L"MaxInstances", MAXDWORD),
                        "legacy APO MaxInstances metadata is written");

    // IsRegisteredFor is a read-only operational verifier: a different DLL
    // path or any missing required metadata must never be reported as ready.
    if (ok) {
        bool wrong_path_registered = true;
        const std::wstring wrongPath = dllPath + L".wrong";
        ok &= Check(registration.IsRegisteredFor(wrongPath, &wrong_path_registered) ==
                    ApoRegistrationResult::Success && !wrong_path_registered,
                    "wrong COM DLL path is not accepted as registered");
    }
    if (ok) {
        HKEY apo = nullptr;
        ok &= Check(RegOpenKeyExW(testRoot, kApoPath, 0, KEY_SET_VALUE, &apo) == ERROR_SUCCESS,
                    "open APO metadata for missing-value verification test");
        if (apo) {
            RegDeleteValueW(apo, L"Flags");
            RegCloseKey(apo);
        }
        bool incomplete_registered = true;
        ok &= Check(registration.IsRegisteredFor(dllPath, &incomplete_registered) ==
                    ApoRegistrationResult::RegistryFailure && !incomplete_registered,
                    "missing APO metadata is reported as inconsistent");
        ok &= Check(SetDword(testRoot, kApoPath, L"Flags", 15),
                    "restore APO metadata after missing-value test");
        incomplete_registered = false;
        ok &= Check(registration.IsRegisteredFor(dllPath, &incomplete_registered) ==
                    ApoRegistrationResult::Success && incomplete_registered,
                    "complete APO metadata verifies after restoration");
    }
    if (ok) ok &= Check(KeyExists(testRoot, kBaselinePath),
                        "first registration creates the MicBridge-only baseline");

    if (ok) ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::Success,
                        "matching registration restores the saved baseline");
    if (ok) ok &= Check(ReadString(testRoot, kClsidPath, nullptr, L"Vendor's prior COM name"),
                        "original CLSID default value is restored");
    if (ok) ok &= Check(ReadString(testRoot, kClsidPath, L"VendorNote", L"keep-this"),
                        "unrelated CLSID value is restored");
    if (ok) ok &= Check(ReadDword(testRoot, kClsidPath, L"VendorNumber", 0x12345678),
                        "original CLSID value type and data are restored");
    if (ok) ok &= Check(ReadString(testRoot,
        L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\VendorChild",
        L"Nested", L"nested-preserved"), "nested CLSID subtree is restored");
    if (ok) ok &= Check(ReadString(testRoot, kApoPath, L"FriendlyName", L"Prior APO Name"),
                        "original APO FriendlyName is restored");
    if (ok) ok &= Check(ReadDword(testRoot, kApoPath, L"VendorFlags", 0x87654321),
                        "unrelated APO metadata is restored");
    if (ok) ok &= Check(ReadString(testRoot, kOtherClsidPath, nullptr, L"Other COM component"),
                        "different CLSID remains untouched");
    if (ok) ok &= Check(ReadString(testRoot, kOtherApoPath, L"FriendlyName", L"Other APO component"),
                        "different APO GUID remains untouched");
    registered = true;
    if (ok) ok &= Check(registration.IsRegisteredFor(dllPath, &registered) ==
                        ApoRegistrationResult::Success && !registered,
                        "unregistration removes MicBridge binding");

    if (ok) ok &= Check(!KeyExists(testRoot, kBaselinePath),
                        "successful final COM restoration clears only the MicBridge baseline snapshot");

    // A later independent application cycle must create a fresh snapshot,
    // and successful final restoration must clear that snapshot as well.
    if (ok) ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::Success,
                        "a later attach creates a fresh baseline after prior uninstall cleanup");
    if (ok) ok &= Check(KeyExists(testRoot, kBaselinePath),
                        "fresh baseline exists while MicBridge is registered");
    if (ok) ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::Success,
                        "later uninstall restores the fresh baseline");
    if (ok) ok &= Check(!KeyExists(testRoot, kBaselinePath),
                        "later successful uninstall clears the fresh baseline");

    // A failed uninstall-time baseline restore must retain the baseline so a
    // later uninstall/recovery attempt can safely retry it.
    if (ok) ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::Success,
                        "register before injected uninstall restoration failure");
    if (ok) {
        micbridge::platform::windows::ConfigureApoRegistrationTestFailures(0, true);
        ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::RegistryFailure,
                    "uninstall reports a failed baseline restoration");
        micbridge::platform::windows::ConfigureApoRegistrationTestFailures(0, false);
        ok &= Check(KeyExists(testRoot, kBaselinePath),
                    "failed uninstall keeps the original registration baseline");
        ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::Success,
                    "uninstall retry restores baseline after transient failure");
        ok &= Check(ReadString(testRoot, kClsidPath, nullptr, L"Vendor's prior COM name"),
                    "uninstall retry restores pre-existing MicBridge CLSID data");
        ok &= Check(ReadString(testRoot, kOtherClsidPath, nullptr, L"Other COM component"),
                    "uninstall retry leaves unrelated CLSID data intact");
    }

    // Deterministic failure after the first registry write must roll back to
    // the original snapshot. The DLL path is still the test executable.
    if (ok) {
        micbridge::platform::windows::ConfigureApoRegistrationTestFailures(3, false);
        ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::RegistryFailure,
                    "injected mid-registration write failure is reported");
        micbridge::platform::windows::ConfigureApoRegistrationTestFailures(0, false);
        ok &= Check(ReadString(testRoot, kClsidPath, nullptr, L"Vendor's prior COM name"),
                    "mid-registration failure restores original CLSID value");
        ok &= Check(ReadString(testRoot, kApoPath, L"FriendlyName", L"Prior APO Name"),
                    "mid-registration failure restores original APO value");
        registered = true;
        ok &= Check(registration.IsRegisteredFor(dllPath, &registered) ==
                    ApoRegistrationResult::Success && !registered,
                    "mid-registration failure leaves no MicBridge DLL binding");
    }

    // If rollback itself fails, retain the baseline and allow explicit
    // UnregisterIfMatches to retry restoration even if no InprocServer32
    // default value was written.
    if (ok) {
        micbridge::platform::windows::ConfigureApoRegistrationTestFailures(3, true);
        ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::RegistryFailure,
                    "rollback failure during partial registration is reported");
        micbridge::platform::windows::ConfigureApoRegistrationTestFailures(0, false);
        ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::Success,
                    "explicit unregister retries a failed partial-registration rollback");
        ok &= Check(ReadString(testRoot, kClsidPath, nullptr, L"Vendor's prior COM name"),
                    "retry after rollback failure restores original CLSID data");
        ok &= Check(ReadString(testRoot, kApoPath, L"FriendlyName", L"Prior APO Name"),
                    "retry after rollback failure restores original APO data");
    }

    // An isolated root with no committed baseline must not be destructively
    // unregistered, even if an unrelated CLSID key exists.
    if (ok) {
        HKEY noBaselineRoot = nullptr;
        ok &= Check(CreateKey(HKEY_CURRENT_USER,
            L"Software\\MicBridgeAPO.Tests.NoBaseline", &noBaselineRoot),
            "create no-baseline isolated hive");
        if (noBaselineRoot) {
            ok &= Check(SetString(noBaselineRoot, kClsidPath, nullptr, L"Do not erase"),
                        "seed no-baseline CLSID value");
            WindowsApoRegistration noBaselineRegistration(noBaselineRoot);
            ok &= Check(noBaselineRegistration.UnregisterIfMatches(dllPath) ==
                        ApoRegistrationResult::Success,
                        "unregister with no MicBridge binding is a no-op");
            ok &= Check(ReadString(noBaselineRoot, kClsidPath, nullptr, L"Do not erase"),
                        "no-baseline unregister preserves unrelated Registry data");
            RegCloseKey(noBaselineRoot);
            RegDeleteTreeW(HKEY_CURRENT_USER, L"Software\\MicBridgeAPO.Tests.NoBaseline");
        } else ok = false;
    }

    // A conflicting COM server must not be overwritten or removed.
    const wchar_t conflictPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\InprocServer32";
    ok &= Check(SetString(testRoot, conflictPath, nullptr, L"C:\\Windows\\System32\\notepad.exe"),
                "seed conflicting COM server");
    if (ok) ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::Conflict,
                        "different existing COM server is not overwritten");
    if (ok) ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::Conflict,
                        "unregister refuses a different COM server");
    if (ok) ok &= Check(ReadString(testRoot, conflictPath, nullptr,
                        L"C:\\Windows\\System32\\notepad.exe"),
                        "conflicting COM server remains untouched");

    RegCloseKey(testRoot);
    // Remove only this test's isolated hive. The production Registry code
    // itself is always addressed by the MicBridge CLSID constants above.
    RegDeleteTreeW(HKEY_CURRENT_USER, rootPath.c_str());
    if (!ok) return 1;
    std::cout << "PASS: HKCU COM/APO registration, immutable first-install baseline, recursive pre-existing registry restoration, metadata, and conflict preservation.\n";
    return 0;
}
