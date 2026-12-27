#include "platform/windows/windows_endpoint_registry.h"
#include "diagnostics/diagnostic_log.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objbase.h>

#include <limits>
#include <string>
#include <vector>

namespace micbridge::platform::windows {
namespace {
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

LONG OpenFxKey(const std::wstring& endpoint_id, REGSAM access, HKEY* key) {
    if (!key) return ERROR_INVALID_PARAMETER;
    *key = nullptr;
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) return ERROR_INVALID_NAME;
    return RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, access, key);
}
void LogRegistryFailure(const wchar_t* stage, const std::wstring& endpoint_id,
                        const std::wstring& value_name, LONG status) {
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", stage, L"FAIL",
        L"endpoint=" + endpoint_id + L" value=" +
        (value_name.empty() ? L"(key)" : value_name) +
        L" win32=" + std::to_wstring(status));
}
}

bool WindowsEndpointRegistry::FxKeyExists(const std::wstring& endpoint_id, bool* exists) {
    if (!exists) return false;
    *exists = false;
    std::wstring path;
    if (!ResolveFxPath(endpoint_id, &path)) return false;
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, KEY_READ, &key);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return true;
    if (status != ERROR_SUCCESS) return false;
    RegCloseKey(key);
    *exists = true;
    return true;
}

bool WindowsEndpointRegistry::ReadValue(const std::wstring& endpoint_id,
    const std::wstring& value_name, std::optional<device::RegistryValue>* value) {
    if (!value) return false;
    value->reset();
    HKEY key = nullptr;
    const LONG openStatus = OpenFxKey(endpoint_id, KEY_QUERY_VALUE, &key);
    if (openStatus != ERROR_SUCCESS) {
        bool exists = false;
        if ((openStatus == ERROR_FILE_NOT_FOUND || openStatus == ERROR_PATH_NOT_FOUND) &&
            FxKeyExists(endpoint_id, &exists) && !exists) return true;
        LogRegistryFailure(L"ReadValue.Open", endpoint_id, value_name, openStatus);
        return false;
    }
    DWORD type = 0, bytes = 0;
    LONG status = RegQueryValueExW(key, value_name.c_str(), nullptr, &type, nullptr, &bytes);
    if (status == ERROR_FILE_NOT_FOUND) { RegCloseKey(key); return true; }
    if (status != ERROR_SUCCESS || bytes > 1024 * 1024 || bytes % sizeof(wchar_t) != 0) {
        RegCloseKey(key);
        LogRegistryFailure(L"ReadValue.QuerySize", endpoint_id, value_name,
            status == ERROR_SUCCESS ? ERROR_INVALID_DATA : status);
        return false;
    }
    std::vector<wchar_t> buffer(bytes / sizeof(wchar_t) + 2, L'\0');
    status = RegQueryValueExW(key, value_name.c_str(), nullptr, &type,
        reinterpret_cast<BYTE*>(buffer.data()), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
        LogRegistryFailure(L"ReadValue.QueryData", endpoint_id, value_name, status);
        return false;
    }
    device::RegistryValue result;
    const size_t length = bytes / sizeof(wchar_t);
    if (type == REG_SZ) {
        result.kind = device::RegistryValueKind::String;
        const size_t chars = length && buffer[length - 1] == L'\0' ? length - 1 : length;
        result.string_value.assign(buffer.data(), chars);
    } else if (type == REG_MULTI_SZ) {
        result.kind = device::RegistryValueKind::MultiString;
        size_t pos = 0;
        while (pos < length && buffer[pos] != L'\0') {
            size_t start = pos;
            while (pos < length && buffer[pos] != L'\0') ++pos;
            result.multi_string_value.emplace_back(buffer.data() + start, pos - start);
            if (pos < length) ++pos;
        }
    } else return false;
    *value = std::move(result);
    return true;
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
        return result + L"]";
    };

    std::optional<device::RegistryValue> previous;
    const bool previous_read = ReadValue(endpoint_id, value_name, &previous);
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.Request", L"INFO",
        L"path=HKLM\\" + path + L" value=" + value_name +
        L" previousReadable=" + (previous_read ? L"1" : L"0") +
        L" previous=" + (previous ? describe(*previous) : L"(absent-or-unreadable)") +
        L" desired=" + describe(value));

    HKEY key = nullptr;
    LONG openStatus = OpenFxKey(endpoint_id, KEY_SET_VALUE, &key);
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.OpenExisting",
        openStatus == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        L"path=HKLM\\" + path + L" access=KEY_SET_VALUE win32=" +
        std::to_wstring(openStatus));

    if (openStatus != ERROR_SUCCESS) {
        HKEY probe = nullptr;
        const LONG readProbe = RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, KEY_READ, &probe);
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
            const LONG parentProbe = RegOpenKeyExW(HKEY_LOCAL_MACHINE, parentPath.c_str(),
                0, KEY_READ, &parent);
            if (parent) RegCloseKey(parent);
            diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.ProbeParentRead",
                parentProbe == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
                L"path=HKLM\\" + parentPath + L" access=KEY_READ win32=" +
                std::to_wstring(parentProbe));
        }

        // Only a confirmed missing key justifies creating it. Access denied,
        // invalid handles, and other failures must retain their original error.
        if (openStatus != ERROR_FILE_NOT_FOUND && openStatus != ERROR_PATH_NOT_FOUND) {
            LogRegistryFailure(L"WriteValue.OpenExisting", endpoint_id, value_name, openStatus);
            return false;
        }

        DWORD disposition = 0;
        openStatus = RegCreateKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, nullptr, 0,
            KEY_SET_VALUE, nullptr, &key, &disposition);
        diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.CreateKey",
            openStatus == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
            L"path=HKLM\\" + path + L" access=KEY_SET_VALUE win32=" +
            std::to_wstring(openStatus) + L" disposition=" +
            std::to_wstring(disposition));
        if (openStatus != ERROR_SUCCESS) return false;
    }

    LONG status = ERROR_INVALID_DATA;
    if (value.kind == device::RegistryValueKind::String) {
        size_t count = value.string_value.size() + 1;
        if (count <= (std::numeric_limits<DWORD>::max)() / sizeof(wchar_t))
            status = RegSetValueExW(key, value_name.c_str(), 0, REG_SZ,
                reinterpret_cast<const BYTE*>(value.string_value.c_str()),
                static_cast<DWORD>(count * sizeof(wchar_t)));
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
    RegCloseKey(key);
    diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.Set",
        status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        L"path=HKLM\\" + path + L" value=" + value_name +
        L" desired=" + describe(value) + L" win32=" + std::to_wstring(status));

    if (status == ERROR_SUCCESS) {
        std::optional<device::RegistryValue> observed;
        const bool readBack = ReadValue(endpoint_id, value_name, &observed);
        const bool matches = readBack && observed &&
            observed->kind == value.kind &&
            (value.kind == device::RegistryValueKind::String
                ? observed->string_value == value.string_value
                : observed->multi_string_value == value.multi_string_value);
        diagnostics::WriteDiagnosticLog(L"EndpointRegistry", L"WriteValue.ReadBack",
            matches ? L"VERIFIED" : L"UNVERIFIED",
            L"path=HKLM\\" + path + L" value=" + value_name +
            L" readable=" + (readBack ? L"1" : L"0") +
            L" observed=" + (observed ? describe(*observed) : L"(absent-or-unreadable)"));
    }
    return status == ERROR_SUCCESS;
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
    if (!ResolveFxPath(endpoint_id, &path)) return false;
    HKEY key = nullptr;
    LONG status = RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, KEY_READ, &key);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return true;
    if (status != ERROR_SUCCESS) return false;
    DWORD subkeys = 0, values = 0;
    status = RegQueryInfoKeyW(key, nullptr, nullptr, nullptr, &subkeys, nullptr,
        nullptr, &values, nullptr, nullptr, nullptr, nullptr);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS || subkeys || values) return status == ERROR_SUCCESS;
    const size_t slash = path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return false;
    HKEY parent = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.substr(0, slash).c_str(), 0,
        KEY_WRITE, &parent) != ERROR_SUCCESS) return false;
    status = RegDeleteKeyW(parent, path.substr(slash + 1).c_str());
    RegCloseKey(parent);
    return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
}
} // namespace micbridge::platform::windows
