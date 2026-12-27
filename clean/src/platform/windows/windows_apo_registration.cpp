#include "platform/windows/windows_apo_registration.h"
#include "diagnostics/diagnostic_log.h"

#include <objbase.h>
#include <cwctype>
#include <vector>

namespace micbridge::platform::windows {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
namespace {
int g_fail_write_number = 0;
int g_write_count = 0;
bool g_fail_restore_once = false;
}
void ConfigureApoRegistrationTestFailures(int fail_write_number, bool fail_restore_once) {
    g_fail_write_number = fail_write_number;
    g_write_count = 0;
    g_fail_restore_once = fail_restore_once;
}
static bool ShouldFailApoTestWrite() {
    ++g_write_count;
    return g_fail_write_number > 0 && g_write_count == g_fail_write_number;
}
static bool ShouldFailApoTestRestore() {
    if (!g_fail_restore_once) return false;
    g_fail_restore_once = false;
    return true;
}
#else
static bool ShouldFailApoTestWrite() { return false; }
static bool ShouldFailApoTestRestore() { return false; }
#endif
namespace {
constexpr wchar_t kApoInterface[] = L"{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}";
constexpr wchar_t kClsidPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kInprocPath[] = L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\\InprocServer32";
constexpr wchar_t kApoPath[] = L"SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr wchar_t kBaselinePath[] = L"SOFTWARE\\MicBridgeAPO\\RegistrationBaseline\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
constexpr DWORD kBaselineVersion = 1;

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
    std::vector<wchar_t> buffer(bytes / sizeof(wchar_t) + 1, L'\0');
    status = RegQueryValueExW(key, nullptr, nullptr, &type,
        reinterpret_cast<BYTE*>(buffer.data()), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) return status;
    value->assign(buffer.data());
    *exists = true;
    return ERROR_SUCCESS;
}

LONG SetString(HKEY root, const wchar_t* path, const wchar_t* name, const std::wstring& value) {
    if (ShouldFailApoTestWrite()) {
        diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Value.TestHook", L"FAIL",
            std::wstring(path) + L" value=" + (name ? name : L"(Default)") +
            L" type=REG_SZ injectedWin32=" + std::to_wstring(ERROR_ACCESS_DENIED));
        return ERROR_ACCESS_DENIED;
    }
    HKEY key = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(root, path, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, &disposition);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Key.OpenOrCreate",
        status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        std::wstring(path) + L" access=KEY_SET_VALUE win32=" + std::to_wstring(status) +
        L" disposition=" + std::to_wstring(disposition));
    if (status != ERROR_SUCCESS) return status;
    const DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
    status = RegSetValueExW(key, name, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(value.c_str()), bytes);
    RegCloseKey(key);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Value.Write", status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        std::wstring(path) + L" value=" + (name ? name : L"(Default)") +
        L" type=REG_SZ data=" + value + L" bytes=" + std::to_wstring(bytes) +
        L" win32=" + std::to_wstring(status));
    return status;
}

LONG SetDword(HKEY root, const wchar_t* path, const wchar_t* name, DWORD value) {
    if (ShouldFailApoTestWrite()) {
        diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Value.TestHook", L"FAIL",
            std::wstring(path) + L" value=" + (name ? name : L"(Default)") +
            L" type=REG_DWORD data=" + std::to_wstring(value) +
            L" injectedWin32=" + std::to_wstring(ERROR_ACCESS_DENIED));
        return ERROR_ACCESS_DENIED;
    }
    HKEY key = nullptr;
    DWORD disposition = 0;
    LONG status = RegCreateKeyExW(root, path, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, &disposition);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Key.OpenOrCreate",
        status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        std::wstring(path) + L" access=KEY_SET_VALUE win32=" + std::to_wstring(status) +
        L" disposition=" + std::to_wstring(disposition));
    if (status != ERROR_SUCCESS) return status;
    status = RegSetValueExW(key, name, 0, REG_DWORD,
        reinterpret_cast<const BYTE*>(&value), sizeof(value));
    RegCloseKey(key);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Value.Write", status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        std::wstring(path) + L" value=" + (name ? name : L"(Default)") +
        L" type=REG_DWORD data=" + std::to_wstring(value) +
        L" bytes=" + std::to_wstring(sizeof(value)) + L" win32=" + std::to_wstring(status));
    return status;
}

LONG ReadNamedString(HKEY key, const wchar_t* name, std::wstring* value) {
    if (!key || !name || !value) return ERROR_INVALID_PARAMETER;
    DWORD type = 0, bytes = 0;
    LONG status = RegQueryValueExW(key, name, nullptr, &type, nullptr, &bytes);
    if (status != ERROR_SUCCESS || type != REG_SZ || bytes < sizeof(wchar_t) || bytes > 65536)
        return status == ERROR_SUCCESS ? ERROR_INVALID_DATA : status;
    std::vector<wchar_t> buffer(bytes / sizeof(wchar_t) + 1, L'\0');
    status = RegQueryValueExW(key, name, nullptr, &type,
        reinterpret_cast<BYTE*>(buffer.data()), &bytes);
    if (status == ERROR_SUCCESS) value->assign(buffer.data());
    return status;
}

LONG ReadDword(HKEY key, const wchar_t* name, DWORD* value) {
    if (!value) return ERROR_INVALID_PARAMETER;
    DWORD type = 0, bytes = sizeof(*value);
    LONG status = RegQueryValueExW(key, name, nullptr, &type,
        reinterpret_cast<BYTE*>(value), &bytes);
    return status == ERROR_SUCCESS && type == REG_DWORD && bytes == sizeof(*value)
        ? ERROR_SUCCESS : ERROR_INVALID_DATA;
}

LONG DeleteTree(HKEY root, const wchar_t* path) {
    std::wstring full(path);
    const size_t slash = full.find_last_of(L'\\');
    if (slash == std::wstring::npos) return ERROR_INVALID_PARAMETER;
    HKEY parent = nullptr;
    LONG status = RegOpenKeyExW(root, full.substr(0, slash).c_str(), 0, KEY_ALL_ACCESS, &parent);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return ERROR_SUCCESS;
    if (status != ERROR_SUCCESS) return status;
    const wchar_t* leaf = full.c_str() + slash + 1;
    status = RegDeleteTreeW(parent, leaf);
    if (status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND)
        status = RegDeleteKeyW(parent, leaf);
    RegCloseKey(parent);
    return status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND ? ERROR_SUCCESS : status;
}


LONG SaveBaseline(HKEY root) {
    HKEY existing = nullptr;
    LONG status = RegOpenKeyExW(root, kBaselinePath, 0, KEY_QUERY_VALUE, &existing);
    if (status == ERROR_SUCCESS) {
        DWORD version = 0;
        status = ReadDword(existing, L"Version", &version);
        RegCloseKey(existing);
        // An existing but incomplete baseline is never overwritten: doing so
        // could destroy the only copy of the pre-install Registry state.
        return status == ERROR_SUCCESS && version == kBaselineVersion
            ? ERROR_SUCCESS : ERROR_INVALID_DATA;
    }
    if (status != ERROR_FILE_NOT_FOUND && status != ERROR_PATH_NOT_FOUND) return status;

    HKEY baseline = nullptr;
    DWORD disposition = 0;
    status = RegCreateKeyExW(root, kBaselinePath, 0, nullptr, 0, KEY_ALL_ACCESS,
        nullptr, &baseline, &disposition);
    if (status != ERROR_SUCCESS) return status;
    if (disposition != REG_CREATED_NEW_KEY) { RegCloseKey(baseline); return ERROR_ALREADY_EXISTS; }

    const wchar_t* targets[] = { kClsidPath, kApoPath };
    const wchar_t* names[] = { L"Clsid", L"Apo" };
    bool ok = true;
    for (size_t i = 0; i < 2 && ok; ++i) {
        HKEY source = nullptr;
        LONG openStatus = RegOpenKeyExW(root, targets[i], 0, KEY_READ, &source);
        const bool existed = openStatus == ERROR_SUCCESS;
        if (openStatus != ERROR_SUCCESS && openStatus != ERROR_FILE_NOT_FOUND &&
            openStatus != ERROR_PATH_NOT_FOUND) { ok = false; break; }
        DWORD flag = existed ? 1u : 0u;
        ok = RegSetValueExW(baseline, i == 0 ? L"ClsidExisted" : L"ApoExisted", 0,
            REG_DWORD, reinterpret_cast<const BYTE*>(&flag), sizeof(flag)) == ERROR_SUCCESS;
        if (existed) {
            HKEY copy = nullptr;
            DWORD copyDisposition = 0;
            LONG createStatus = RegCreateKeyExW(baseline, names[i], 0, nullptr, 0,
                KEY_ALL_ACCESS, nullptr, &copy, &copyDisposition);
            if (createStatus == ERROR_SUCCESS)
                createStatus = RegCopyTreeW(source, nullptr, copy);
            if (copy) RegCloseKey(copy);
            if (createStatus != ERROR_SUCCESS) ok = false;
            RegCloseKey(source);
        }
    }
    // Version is the commit marker and is written only after both snapshots.
    if (ok) {
        DWORD version = kBaselineVersion;
        ok = RegSetValueExW(baseline, L"Version", 0, REG_DWORD,
            reinterpret_cast<const BYTE*>(&version), sizeof(version)) == ERROR_SUCCESS;
    }
    RegCloseKey(baseline);
    if (!ok) {
        DeleteTree(root, kBaselinePath);
        return ERROR_WRITE_FAULT;
    }
    return ERROR_SUCCESS;
}

LONG RestoreOne(HKEY root, HKEY baseline, const wchar_t* targetPath,
                const wchar_t* baselineChild, const wchar_t* existedName) {
    DWORD existed = 0;
    LONG status = ReadDword(baseline, existedName, &existed);
    if (status != ERROR_SUCCESS || existed > 1) return ERROR_INVALID_DATA;
    HKEY source = nullptr, destination = nullptr;
    // Validate/open the complete saved subtree before touching the live tree.
    // A missing or corrupt baseline must never cause deletion of live COM data.
    if (existed) {
        status = RegOpenKeyExW(baseline, baselineChild, 0, KEY_READ, &source);
        if (status != ERROR_SUCCESS) {
            diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.Validate", L"FAIL", baselineChild);
            return status;
        }
    }
    status = DeleteTree(root, targetPath);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.RestoreTree", status == ERROR_SUCCESS ? L"DELETE_SUCCESS" : L"DELETE_FAIL", targetPath);
    if (status != ERROR_SUCCESS || !existed) {
        if (source) RegCloseKey(source);
        return status;
    }
    DWORD disposition = 0;
    status = RegCreateKeyExW(root, targetPath, 0, nullptr, 0, KEY_ALL_ACCESS,
        nullptr, &destination, &disposition);
    if (status == ERROR_SUCCESS) status = RegCopyTreeW(source, nullptr, destination);
    if (destination) RegCloseKey(destination);
    RegCloseKey(source);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.RestoreTree", status == ERROR_SUCCESS ? L"RESTORE_SUCCESS" : L"RESTORE_FAIL", targetPath);
    return status;
}

LONG RestoreBaseline(HKEY root) {
    if (ShouldFailApoTestRestore()) return ERROR_ACCESS_DENIED;
    HKEY baseline = nullptr;
    LONG status = RegOpenKeyExW(root, kBaselinePath, 0, KEY_READ, &baseline);
    if (status != ERROR_SUCCESS) return status;
    DWORD version = 0;
    status = ReadDword(baseline, L"Version", &version);
    if (status == ERROR_SUCCESS && version == kBaselineVersion)
        status = RestoreOne(root, baseline, kClsidPath, L"Clsid", L"ClsidExisted");
    if (status == ERROR_SUCCESS)
        status = RestoreOne(root, baseline, kApoPath, L"Apo", L"ApoExisted");
    RegCloseKey(baseline);
    return status;
}

LONG RestoreAndClearBaseline(HKEY root) {
    LONG status = RestoreBaseline(root);
    if (status != ERROR_SUCCESS) return status;
    // The saved snapshot is product-owned and is removed only after both
    // MicBridge CLSID trees have been restored successfully.
    status = DeleteTree(root, kBaselinePath);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.Cleanup",
        status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL",
        L"SOFTWARE\\MicBridgeAPO\\RegistrationBaseline\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}");
    return status;
}
} // namespace

WindowsApoRegistration::WindowsApoRegistration(HKEY root) noexcept : root_(root) {}

ApoRegistrationResult WindowsApoRegistration::Register(const std::wstring& dll_path) {
    diagnostics::WriteDiagnosticLog(L"COM", L"Register.Start", L"ENTER", dll_path);
    std::wstring full;
    if (!root_ || !FullPath(dll_path, &full) ||
        GetFileAttributesW(full.c_str()) == INVALID_FILE_ATTRIBUTES)
        return ApoRegistrationResult::InvalidArgument;

    std::wstring existing;
    bool exists = false;
    const LONG readStatus = ReadDefaultString(root_, kInprocPath, &existing, &exists);
    if (readStatus != ERROR_SUCCESS) {
        diagnostics::WriteDiagnosticLog(L"COM", L"Register.ReadInproc", L"FAIL",
            L"win32=" + std::to_wstring(readStatus) + L" path=" + std::wstring(kInprocPath));
        return ApoRegistrationResult::RegistryFailure;
    }
    if (exists) {
        std::wstring existingFull;
        if (!FullPath(existing, &existingFull) || !EqualPath(existingFull, full))
            return ApoRegistrationResult::Conflict;
    }

    const LONG baselineStatus = SaveBaseline(root_);
    if (baselineStatus != ERROR_SUCCESS) {
        diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.Save", L"FAIL",
            dll_path + L" win32=" + std::to_wstring(baselineStatus));
        return ApoRegistrationResult::RegistryFailure;
    }
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.Save", L"SUCCESS", dll_path);

    const bool written =
        SetString(root_, kClsidPath, nullptr, L"MicBridge APO") == ERROR_SUCCESS &&
        SetString(root_, kInprocPath, nullptr, full) == ERROR_SUCCESS &&
        SetString(root_, kInprocPath, L"ThreadingModel", L"Both") == ERROR_SUCCESS &&
        SetString(root_, kApoPath, L"FriendlyName", L"MicBridge APO") == ERROR_SUCCESS &&
        SetString(root_, kApoPath, L"Copyright", L"MicBridge APO") == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MajorVersion", 1) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MinorVersion", 0) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MinInputConnections", 1) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MaxInputConnections", 1) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MinOutputConnections", 1) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MaxOutputConnections", 1) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"NumAPOInterfaces", 1) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"Flags", 15) == ERROR_SUCCESS &&
        SetDword(root_, kApoPath, L"MaxInstances", MAXDWORD) == ERROR_SUCCESS &&
        SetString(root_, kApoPath, L"APOInterface0", kApoInterface) == ERROR_SUCCESS;

    if (!written) {
        // A failed write must not leave a half-registered APO. Surface a
        // rollback failure as RegistryFailure as well; the saved baseline is
        // retained so a later recovery attempt can restore it.
        const LONG rollback_status = RestoreBaseline(root_);
        diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Register.Rollback", rollback_status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL", dll_path + L" error=" + std::to_wstring(rollback_status));
        diagnostics::WriteDiagnosticLog(L"COM", L"Register.Complete", L"FAIL", dll_path);
        return ApoRegistrationResult::RegistryFailure;
    }

    bool verified = false;
    const auto result = IsRegisteredFor(full, &verified);
    if (result != ApoRegistrationResult::Success || !verified) {
        const LONG rollbackStatus = RestoreBaseline(root_);
        diagnostics::WriteDiagnosticLog(L"COM", L"Register.Verify", L"FAIL",
            dll_path + L" registrationResult=" +
            std::to_wstring(static_cast<int>(result)) + L" verified=" +
            std::to_wstring(verified ? 1 : 0) + L" rollbackWin32=" +
            std::to_wstring(rollbackStatus));
        return ApoRegistrationResult::RegistryFailure;
    }
    diagnostics::WriteDiagnosticLog(L"COM", L"Register.Complete", L"SUCCESS", dll_path);
    return ApoRegistrationResult::Success;
}

ApoRegistrationResult WindowsApoRegistration::IsRegisteredFor(
    const std::wstring& dll_path, bool* registered) const {
    if (!registered) return ApoRegistrationResult::InvalidArgument;
    *registered = false;
    std::wstring full;
    if (!root_ || !FullPath(dll_path, &full)) return ApoRegistrationResult::InvalidArgument;
    std::wstring existing;
    bool exists = false;
    const LONG readStatus = ReadDefaultString(root_, kInprocPath, &existing, &exists);
    if (readStatus != ERROR_SUCCESS) {
        diagnostics::WriteDiagnosticLog(L"COM", L"IsRegisteredFor.ReadInproc", L"FAIL",
            L"win32=" + std::to_wstring(readStatus));
        return ApoRegistrationResult::RegistryFailure;
    }
    if (!exists) return ApoRegistrationResult::Success;
    std::wstring existingFull;
    if (!FullPath(existing, &existingFull)) return ApoRegistrationResult::Conflict;
    if (!EqualPath(existingFull, full)) return ApoRegistrationResult::Success;

    std::wstring clsid_name;
    bool clsid_name_exists = false;
    if (ReadDefaultString(root_, kClsidPath, &clsid_name, &clsid_name_exists) != ERROR_SUCCESS ||
        !clsid_name_exists || clsid_name != L"MicBridge APO")
        return ApoRegistrationResult::RegistryFailure;

    // A matching InprocServer32 path alone is not a usable APO registration.
    // Validate every operational metadata value written by Register().
    HKEY inproc = nullptr, apo = nullptr;
    LONG status = RegOpenKeyExW(root_, kInprocPath, 0, KEY_QUERY_VALUE, &inproc);
    if (status != ERROR_SUCCESS) return ApoRegistrationResult::RegistryFailure;
    std::wstring threading_model;
    status = ReadNamedString(inproc, L"ThreadingModel", &threading_model);
    RegCloseKey(inproc);
    if (status != ERROR_SUCCESS || threading_model != L"Both")
        return ApoRegistrationResult::RegistryFailure;

    status = RegOpenKeyExW(root_, kApoPath, 0, KEY_QUERY_VALUE, &apo);
    if (status != ERROR_SUCCESS) return ApoRegistrationResult::RegistryFailure;
    const struct { const wchar_t* name; DWORD value; } expected_dwords[] = {
        {L"MajorVersion", 1}, {L"MinorVersion", 0},
        {L"MinInputConnections", 1}, {L"MaxInputConnections", 1},
        {L"MinOutputConnections", 1}, {L"MaxOutputConnections", 1},
        {L"NumAPOInterfaces", 1}, {L"Flags", 15}, {L"MaxInstances", MAXDWORD}
    };
    bool metadata_matches = true;
    for (const auto& item : expected_dwords) {
        DWORD value = 0;
        if (ReadDword(apo, item.name, &value) != ERROR_SUCCESS || value != item.value) {
            metadata_matches = false;
            break;
        }
    }
    std::wstring friendly_name, copyright, interface_id;
    if (metadata_matches)
        metadata_matches = ReadNamedString(apo, L"FriendlyName", &friendly_name) == ERROR_SUCCESS &&
            friendly_name == L"MicBridge APO";
    if (metadata_matches)
        metadata_matches = ReadNamedString(apo, L"Copyright", &copyright) == ERROR_SUCCESS &&
            copyright == L"MicBridge APO";
    if (metadata_matches)
        metadata_matches = ReadNamedString(apo, L"APOInterface0", &interface_id) == ERROR_SUCCESS &&
            _wcsicmp(interface_id.c_str(), kApoInterface) == 0;
    RegCloseKey(apo);
    if (!metadata_matches) return ApoRegistrationResult::RegistryFailure;

    *registered = true;
    return ApoRegistrationResult::Success;
}

ApoRegistrationResult WindowsApoRegistration::UnregisterIfMatches(
    const std::wstring& dll_path) {
    diagnostics::WriteDiagnosticLog(L"COM", L"Unregister.Start", L"ENTER", dll_path);
    std::wstring full;
    if (!root_ || !FullPath(dll_path, &full)) return ApoRegistrationResult::InvalidArgument;
    std::wstring existing;
    bool exists = false;
    const LONG readStatus = ReadDefaultString(root_, kInprocPath, &existing, &exists);
    if (readStatus != ERROR_SUCCESS) {
        diagnostics::WriteDiagnosticLog(L"COM", L"Unregister.ReadInproc", L"FAIL",
            L"win32=" + std::to_wstring(readStatus));
        return ApoRegistrationResult::RegistryFailure;
    }
    if (!exists) {
        // A prior registration attempt may have failed before writing the
        // InprocServer32 binding and its rollback may also have failed.
        HKEY baseline = nullptr;
        LONG baselineStatus = RegOpenKeyExW(root_, kBaselinePath, 0, KEY_READ, &baseline);
        if (baselineStatus == ERROR_FILE_NOT_FOUND || baselineStatus == ERROR_PATH_NOT_FOUND)
            return ApoRegistrationResult::Success;
        if (baselineStatus != ERROR_SUCCESS) return ApoRegistrationResult::RegistryFailure;
        RegCloseKey(baseline);
        return RestoreAndClearBaseline(root_) == ERROR_SUCCESS
            ? ApoRegistrationResult::Success : ApoRegistrationResult::RegistryFailure;
    }
    std::wstring existingFull;
    if (!FullPath(existing, &existingFull) || !EqualPath(existingFull, full))
        return ApoRegistrationResult::Conflict;

    // Never delete the COM/APO trees. Restore exactly what was present before
    // the first MicBridge registration; without a committed baseline, fail
    // closed rather than erase unknown Registry data.
    const LONG restore_status = RestoreAndClearBaseline(root_);
    diagnostics::WriteDiagnosticLog(L"Registry", L"COM.Baseline.Restore", restore_status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL", dll_path + L" error=" + std::to_wstring(restore_status));
    diagnostics::WriteDiagnosticLog(L"COM", L"Unregister.Complete", restore_status == ERROR_SUCCESS ? L"SUCCESS" : L"FAIL", dll_path);
    return restore_status == ERROR_SUCCESS
        ? ApoRegistrationResult::Success : ApoRegistrationResult::RegistryFailure;
}

} // namespace micbridge::platform::windows
