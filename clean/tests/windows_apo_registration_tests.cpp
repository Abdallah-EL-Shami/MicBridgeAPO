#include "platform/windows/windows_apo_registration.h"

#include <windows.h>
#include <objbase.h>
#include <iostream>
#include <string>

using micbridge::platform::windows::ApoRegistrationResult;
using micbridge::platform::windows::WindowsApoRegistration;

namespace {
bool Check(bool value, const char* message) {
    if (!value) std::cerr << "FAIL: " << message << "\n";
    return value;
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
}

int wmain() {
    wchar_t id[40]{};
    const GUID testId = {0x8a6f7c21,0x54b1,0x4f19,{0x91,0x11,0x44,0x28,0x55,0x63,0x77,0x90}};
    if (!StringFromGUID2(testId, id, 40)) return 1;
    std::wstring rootPath = L"Software\\MicBridgeAPO.Tests\\";
    rootPath += id;
    HKEY testRoot = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, rootPath.c_str(), 0, nullptr, 0,
        KEY_ALL_ACCESS, nullptr, &testRoot, nullptr) != ERROR_SUCCESS) return 1;

    wchar_t module[MAX_PATH]{};
    const DWORD length = GetModuleFileNameW(nullptr, module, MAX_PATH);
    bool ok = length > 0 && length < MAX_PATH;
    const std::wstring dllPath(module);
    WindowsApoRegistration registration(testRoot);

    if (ok) ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::Success,
                        "registration succeeds in isolated HKCU test hive");
    bool registered = false;
    if (ok) ok &= Check(registration.IsRegisteredFor(dllPath, &registered) ==
                        ApoRegistrationResult::Success && registered,
                        "registered DLL path is read back");

    const wchar_t apoPath[] = L"SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    if (ok) ok &= Check(ReadDword(testRoot, apoPath, L"Flags", 15),
                        "legacy APO Flags metadata is written");
    if (ok) ok &= Check(ReadDword(testRoot, apoPath, L"MaxInstances", MAXDWORD),
                        "legacy APO MaxInstances metadata is written");

    if (ok) ok &= Check(registration.UnregisterIfMatches(dllPath) ==
                        ApoRegistrationResult::Success,
                        "matching registration can be removed");
    registered = true;
    if (ok) ok &= Check(registration.IsRegisteredFor(dllPath, &registered) ==
                        ApoRegistrationResult::Success && !registered,
                        "unregistration removes matching registration");

    const wchar_t inprocPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\InprocServer32";
    HKEY conflictKey = nullptr;
    DWORD disposition = 0;
    if (RegCreateKeyExW(testRoot, inprocPath, 0, nullptr, 0, KEY_SET_VALUE,
        nullptr, &conflictKey, &disposition) != ERROR_SUCCESS) ok = false;
    if (conflictKey) {
        const wchar_t other[] = L"C:\\Windows\\System32\\notepad.exe";
        RegSetValueExW(conflictKey, nullptr, 0, REG_SZ,
            reinterpret_cast<const BYTE*>(other), sizeof(other));
        RegCloseKey(conflictKey);
    }
    if (ok) ok &= Check(registration.Register(dllPath) == ApoRegistrationResult::Conflict,
                        "different existing COM server is not overwritten");
    if (ok) ok &= Check(registration.UnregisterIfMatches(dllPath) == ApoRegistrationResult::Conflict,
                        "unregister refuses a different COM server");

    RegCloseKey(testRoot);
    RegDeleteTreeW(HKEY_CURRENT_USER, rootPath.c_str());
    if (!ok) return 1;
    std::cout << "PASS: isolated COM/APO registration, exact DLL binding, metadata, safe unregister and conflict preservation.\n";
    return 0;
}
