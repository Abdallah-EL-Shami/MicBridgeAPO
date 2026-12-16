#include "platform/windows/windows_apo_registration.h"

#include <objbase.h>
#include <cwctype>
#include <vector>

namespace micbridge::platform::windows {
namespace {
constexpr wchar_t kClsid[] = L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kApoInterface[] = L"{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}";
constexpr wchar_t kClsidPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kInprocPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\InprocServer32";
constexpr wchar_t kApoPath[] = L"SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";

bool FullPath(const std::wstring& input, std::wstring* output) {
    if (!output || input.empty()) return false;
    DWORD needed = GetFullPathNameW(input.c_str(), 0, nullptr, nullptr);
    if (!needed || needed > 32767) return false;
    std::vector<wchar_t> buffer(needed + 1);
    DWORD written = GetFullPathNameW(input.c_str(), static_cast<DWORD>(buffer.size()), buffer.data(), nullptr);
    if (!written || written >= buffer.size()) return false;
    *output = buffer.data();
    return true;
}

bool EqualPath(const std::wstring& a, const std::wstring& b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i)
        if (std::towlower(a[i]) != std::towlower(b[i])) return false;
    return true;
}

LONG ReadDefaultString(HKEY root, const wchar_t* path, std::wstring* value, bool* exists) {
    if (!value || !exists) return ERROR_INVALID_PARAMETER;
    value->clear(); *exists = false;
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(root, path, 0, KEY_QUERY_VALUE, &key);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return ERROR_SUCCESS;
    if (status != ERROR_SUCCESS) return status;
    DWORD type = 0, bytes = 0;
    status = RegQueryValueExW(key, nullptr, nullptr, &type, nullptr, &bytes);
    if (status == ERROR_FILE_NOT_FOUND) { RegCloseKey(key); return ERROR_SUCCESS; }
    if (status != ERROR_SUCCESS || type != REG_SZ || bytes < sizeof(wchar_t) || bytes > 65536) {
        RegCloseKey(key); return ERROR_INVALID_DATA;
    }
    std::vector<wchar_t> buffer(bytes / sizeof(wchar_t) + 1, L'\\0');
    status = RegQueryValueExW(key, nullptr, nullptr, &type,
        reinterpret_cast<BYTE*>(buffer.data()), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) return status;
    value->assign(buffer.data());
    *exists = true;
    return ERROR_SUCCESS;
}

LONG SetString(HKEY root, const wchar_t* path, const wchar_t* name, const std::wstring& value) {
    HKEY key = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(root, path, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, &disposition);
    if (status != ERROR_SUCCESS) return status;
    const DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
    status = RegSetValueExW(key, name, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(value.c_str()), bytes);
    RegCloseKey(key);
    return status;
}

LONG SetDword(HKEY root, const wchar_t* path, const wchar_t* name, DWORD value) {
    HKEY key = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(root, path, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, &disposition);
    if (status != ERROR_SUCCESS) return status;
    status = RegSetValueExW(key, name, 0, REG_DWORD,
        reinterpret_cast<const BYTE*>(&value), sizeof(value));
    RegCloseKey(key);
    return status;
}
} // namespace

WindowsApoRegistration::WindowsApoRegistration(HKEY root) noexcept : root_(root) {}

ApoRegistrationResult WindowsApoRegistration::Register(const std::wstring& dll_path) {
    std::wstring full;
    if (!root_ || !FullPath(dll_path, &full) ||
        GetFileAttributesW(full.c_str()) == INVALID_FILE_ATTRIBUTES)
        return ApoRegistrationResult::InvalidArgument;

    std::wstring existing;
    bool exists = false;
    if (ReadDefaultString(root_, kInprocPath, &existing, &exists) != ERROR_SUCCESS)
        return ApoRegistrationResult::RegistryFailure;
    if (exists) {
        std::wstring existingFull;
        if (!FullPath(existing, &existingFull) || !EqualPath(existingFull, full))
            return ApoRegistrationResult::Conflict;
    }

    if (SetString(root_, kClsidPath, nullptr, L"MicBridge APO") != ERROR_SUCCESS ||
        SetString(root_, kInprocPath, nullptr, full) != ERROR_SUCCESS ||
        SetString(root_, kInprocPath, L"ThreadingModel", L"Both") != ERROR_SUCCESS ||
        SetString(root_, kApoPath, L"FriendlyName", L"MicBridge APO") != ERROR_SUCCESS ||
        SetString(root_, kApoPath, L"Copyright", L"MicBridge APO") != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MajorVersion", 1) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MinorVersion", 0) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MinInputConnections", 1) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MaxInputConnections", 1) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MinOutputConnections", 1) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MaxOutputConnections", 1) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"NumAPOInterfaces", 1) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"Flags", 15) != ERROR_SUCCESS ||
        SetDword(root_, kApoPath, L"MaxInstances", MAXDWORD) != ERROR_SUCCESS ||
        SetString(root_, kApoPath, L"APOInterface0", kApoInterface) != ERROR_SUCCESS)
        return ApoRegistrationResult::RegistryFailure;

    bool verified = false;
    const auto result = IsRegisteredFor(full, &verified);
    return result == ApoRegistrationResult::Success && verified
        ? ApoRegistrationResult::Success : ApoRegistrationResult::RegistryFailure;
}

ApoRegistrationResult WindowsApoRegistration::IsRegisteredFor(
    const std::wstring& dll_path, bool* registered) const {
    if (!registered) return ApoRegistrationResult::InvalidArgument;
    *registered = false;
    std::wstring full;
    if (!root_ || !FullPath(dll_path, &full)) return ApoRegistrationResult::InvalidArgument;
    std::wstring existing;
    bool exists = false;
    if (ReadDefaultString(root_, kInprocPath, &existing, &exists) != ERROR_SUCCESS)
        return ApoRegistrationResult::RegistryFailure;
    if (!exists) return ApoRegistrationResult::Success;
    std::wstring existingFull;
    if (!FullPath(existing, &existingFull)) return ApoRegistrationResult::Conflict;
    *registered = EqualPath(existingFull, full);
    return ApoRegistrationResult::Success;
}

ApoRegistrationResult WindowsApoRegistration::UnregisterIfMatches(
    const std::wstring& dll_path) {
    std::wstring full;
    if (!root_ || !FullPath(dll_path, &full)) return ApoRegistrationResult::InvalidArgument;
    std::wstring existing;
    bool exists = false;
    if (ReadDefaultString(root_, kInprocPath, &existing, &exists) != ERROR_SUCCESS)
        return ApoRegistrationResult::RegistryFailure;
    if (!exists) return ApoRegistrationResult::Success;
    std::wstring existingFull;
    if (!FullPath(existing, &existingFull) || !EqualPath(existingFull, full))
        return ApoRegistrationResult::Conflict;
    LONG status = RegDeleteTreeW(root_, kApoPath);
    if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND && status != ERROR_PATH_NOT_FOUND)
        return ApoRegistrationResult::RegistryFailure;
    status = RegDeleteTreeW(root_, kClsidPath);
    return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND
        ? ApoRegistrationResult::Success : ApoRegistrationResult::RegistryFailure;
}

} // namespace micbridge::platform::windows
