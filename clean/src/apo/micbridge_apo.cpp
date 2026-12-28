// MicBridgeAPO.cpp
// Endpoint-effect APO للمايك: يرسل الصوت إلى Cantabile بصيغة ReaStream
// ويستقبل الصوت المعالج بصيغة ReaStream ويضعه مكان المايك.
//
// صيغة حزمة ReaStream (مأخوذة من التقاط Wireshark، كل الأرقام little-endian):
//   0  : "MRSR"            4 بايت
//   4  : حجم الحزمة كاملة   uint32  (47 + حجم الصوت)
//   8  : المعرّف            32 بايت (نص + أصفار)
//   40 : عدد القنوات        uint8
//   41 : معدل العينة        uint32
//   45 : حجم الصوت بالبايت  uint16
//   47 : عينات float32 (أقصاها 1200 بايت = 300 عينة في الحزمة)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <windows.h>
#include <unknwn.h>
#include <objbase.h>
#include <winreg.h>
#include <mmreg.h>
#include <mmdeviceapi.h>
#include <audioenginebaseapo.h>
#include <baseaudioprocessingobject.h>
#include <strsafe.h>
#include <wincrypt.h>

#include <algorithm>
#include <atomic>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <new>
#include <mutex>
#include <vector>
#include "mb_core.h"
#include "audio_sample_converter.h"

// {A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}
static const GUID CLSID_MicBridgeAPO =
    {0xA3F6C1D2, 0x7B84, 0x4E19, {0x9C, 0x55, 0x2D, 0x8E, 0x1F, 0x0B, 0x6A, 0x47}};

static std::atomic<long> g_objects{0};
static std::atomic<long> g_nextObjectId{0};
static std::atomic<long> g_factoryRefs{0};
static std::atomic<long> g_serverLocks{0};
static HMODULE g_module = nullptr;

// ---------------------------------------------------------------- مسارات وسجل
static void DataPath(wchar_t* out, size_t n, const wchar_t* file) {
    wchar_t base[MAX_PATH];
    DWORD r = GetEnvironmentVariableW(L"ProgramData", base, MAX_PATH);
    if (!r || r >= MAX_PATH) wcscpy_s(base, L"C:\\ProgramData");
    swprintf_s(out, n, L"%s\\MicBridgeAPO\\%s", base, file);
}

// Endpoint preferences are keyed by the exact Windows capture endpoint ID.
static bool EndpointControlPath(const wchar_t* endpointId, wchar_t* out, size_t chars) {
    if (!endpointId || !endpointId[0] || !out || chars == 0) return false;
    char endpointIdUtf8[2048] = {};
    const int converted = WideCharToMultiByte(CP_UTF8, 0, endpointId, -1,
        endpointIdUtf8, (int)sizeof(endpointIdUtf8), nullptr, nullptr);
    if (converted <= 1) return false;
    HCRYPTPROV provider = 0;
    HCRYPTHASH endpointHash = 0;
    BYTE digest[32] = {};
    DWORD digestBytes = sizeof(digest);
    bool hashOk = CryptAcquireContextW(&provider, nullptr, nullptr, PROV_RSA_AES, CRYPT_VERIFYCONTEXT) != FALSE;
    if (hashOk) hashOk = CryptCreateHash(provider, CALG_SHA_256, 0, 0, &endpointHash) != FALSE;
    if (hashOk) hashOk = CryptHashData(endpointHash,
        reinterpret_cast<const BYTE*>(endpointIdUtf8), (DWORD)(converted - 1), 0) != FALSE;
    if (hashOk) hashOk = CryptGetHashParam(endpointHash, HP_HASHVAL, digest, &digestBytes, 0) != FALSE;
    if (endpointHash) CryptDestroyHash(endpointHash);
    if (provider) CryptReleaseContext(provider, 0);
    if (!hashOk || digestBytes != sizeof(digest)) return false;
    static const wchar_t hex[] = L"0123456789abcdef";
    wchar_t hashName[65] = {};
    for (size_t i = 0; i < sizeof(digest); ++i) {
        hashName[i * 2] = hex[digest[i] >> 4];
        hashName[i * 2 + 1] = hex[digest[i] & 0x0f];
    }
    wchar_t directory[MAX_PATH] = {};
    DataPath(directory, ARRAYSIZE(directory), L"State\\EndpointControl");
    return SUCCEEDED(StringCchPrintfW(out, chars, L"%s\\%s.ini", directory, hashName));
}
static bool ReadEndpointProcessingEnabled(const wchar_t* endpointId) {
    wchar_t path[MAX_PATH] = {};
    if (!EndpointControlPath(endpointId, path, ARRAYSIZE(path))) return true;
    return GetPrivateProfileIntW(L"Endpoint", L"Enabled", 1, path) != 0;
}

static ULONG EnumerateLocalIPv4(std::vector<DWORD>& addresses) {
    addresses.clear();
    addresses.push_back(htonl(INADDR_LOOPBACK));

    ULONG bytes = 0;
    ULONG rc = GetAdaptersAddresses(AF_INET,
        GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER,
        nullptr, nullptr, &bytes);
    if (rc == ERROR_NO_DATA) return NO_ERROR;
    if (rc != ERROR_BUFFER_OVERFLOW || bytes == 0) return rc;

    std::vector<BYTE> storage(bytes);
    auto* adapters = reinterpret_cast<PIP_ADAPTER_ADDRESSES>(storage.data());
    rc = GetAdaptersAddresses(AF_INET,
        GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER,
        nullptr, adapters, &bytes);
    if (rc != NO_ERROR) return rc;

    for (auto* adapter = adapters; adapter; adapter = adapter->Next) {
        for (auto* unicast = adapter->FirstUnicastAddress; unicast; unicast = unicast->Next) {
            if (!unicast->Address.lpSockaddr || unicast->Address.lpSockaddr->sa_family != AF_INET)
                continue;
            const auto* address = reinterpret_cast<const sockaddr_in*>(unicast->Address.lpSockaddr);
            if (address->sin_addr.s_addr != htonl(INADDR_ANY) &&
                address->sin_addr.s_addr != htonl(INADDR_BROADCAST))
                addresses.push_back(address->sin_addr.s_addr);
        }
    }
    std::sort(addresses.begin(), addresses.end());
    addresses.erase(std::unique(addresses.begin(), addresses.end()), addresses.end());
    return NO_ERROR;
}
static bool IsLocalIPv4(DWORD address, const std::vector<DWORD>& localAddresses) {
    return std::find(localAddresses.begin(), localAddresses.end(), address) != localAddresses.end();
}

static SRWLOCK g_logLock = SRWLOCK_INIT;

// Mirror APO lifecycle diagnostics into the backend log. This channel remains
// independent of MicBridge.log, so a failure opening the APO's primary log can
// still be reported when the shared ProgramData Logs directory is writable.
static bool IsBackendDiagnosticMessage(const char* message) {
    if (!message) return false;

    // Preserve lifecycle transitions and low-volume APO summaries, while
    // forwarding warnings/errors/rejections regardless of their position in
    // the message. Do not require a leading space before WARNING/ERROR:
    // Log() prefixes timestamps, so both beginning-of-message and embedded
    // diagnostics must be recognized.
    static const char* const lifecycle[] = {
        "DllGetClassObject", "DllCanUnloadNow", "DLL_CAN_UNLOAD_NOW",
        "APO object", "GetRegistrationProperties", "CreateInstance",
        "Initialize", "IsInputFormatSupported", "IsOutputFormatSupported",
        "GetEffectsList", "LockForProcess", "UnlockForProcess",
        "APOProcess summary", "WriteStatus", "StartBridge",
        "Started:", "Stopped:", "endpoint identity unavailable"
    };
    for (const char* token : lifecycle) {
        if (strstr(message, token) != nullptr) return true;
    }

    // Include common casing variants because APO messages are authored by
    // several subsystems and do not share one capitalization convention.
    static const char* const failureMarkers[] = {
        "WARNING", "Warning", "warning",
        "ERROR", "Error", "error",
        "FAILED", "Failed", "failed",
        "FAIL", "Fail", "fail",
        "REJECT", "Reject", "reject", "rejected",
        "INVALID", "Invalid", "invalid",
        "DEGRADED", "Degraded", "degraded",
        "REFUSED", "Refused", "refused",
        "TIMEOUT", "Timeout", "timeout",
        "UNAVAILABLE", "Unavailable", "unavailable",
        "DENIED", "Denied", "denied",
        "bad ", "Bad "
    };
    for (const char* marker : failureMarkers) {
        if (strstr(message, marker) != nullptr) return true;
    }
    return false;
}

static bool AppendBackendDiagnostic(const char* message) {
    // Keep high-volume transport/format traces in MicBridge.log, but never
    // drop an APO lifecycle event, warning, error, or rejected operation.
    if (!message) return false;
    if (!IsBackendDiagnosticMessage(message)) return true;

    wchar_t backendPath[MAX_PATH] = {};
    DataPath(backendPath, ARRAYSIZE(backendPath), L"Logs\\MicBridge-Backend.log");

    HANDLE file = CreateFileW(backendPath, FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
        OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        char failure[512] = {};
        _snprintf_s(failure, sizeof(failure), _TRUNCATE,
            "[MicBridge][APO] CreateFileW(MicBridge-Backend.log) failed path=%ls win32=%lu\n",
            backendPath, error);
        OutputDebugStringA(failure);
        return false;
    }

    char line[1536] = {};
    SYSTEMTIME st{};
    GetLocalTime(&st);
    const int prefix = _snprintf_s(line, sizeof(line), _TRUNCATE,
        "%04u-%02u-%02u %02u:%02u:%02u.%03u [PID=%lu TID=%lu] [APO] ",
        st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
        st.wMilliseconds, GetCurrentProcessId(), GetCurrentThreadId());
    if (prefix < 0) {
        CloseHandle(file);
        OutputDebugStringA("[MicBridge][APO] Backend diagnostic prefix formatting failed.\n");
        return false;
    }

    const size_t available = sizeof(line) - static_cast<size_t>(prefix) - 3;
    const size_t messageLength = message ? strnlen_s(message, available) : 0;
    if (messageLength) memcpy(line + prefix, message, messageLength);
    line[prefix + messageLength] = '\r';
    line[prefix + messageLength + 1] = '\n';
    const DWORD expected = static_cast<DWORD>(prefix + messageLength + 2);

    DWORD written = 0;
    const BOOL writeOk = WriteFile(file, line, expected, &written, nullptr);
    const DWORD writeError = writeOk
        ? (written == expected ? ERROR_SUCCESS : ERROR_WRITE_FAULT)
        : GetLastError();
    const BOOL flushOk = writeOk && written == expected ? FlushFileBuffers(file) : FALSE;
    const DWORD flushError = flushOk ? ERROR_SUCCESS :
        (writeOk && written == expected ? GetLastError() : ERROR_SUCCESS);
    CloseHandle(file);

    if (!writeOk || written != expected || !flushOk) {
        char failure[512] = {};
        _snprintf_s(failure, sizeof(failure), _TRUNCATE,
            "[MicBridge][APO] Backend diagnostic append failed path=%ls writeWin32=%lu flushWin32=%lu\n",
            backendPath, writeError, flushError);
        OutputDebugStringA(failure);
        return false;
    }
    return true;
}

static void LogDebugFailure(const wchar_t* operation, const wchar_t* path, DWORD error) {
    wchar_t message[1024] = {};
    const HRESULT formatHr = StringCchPrintfW(message, ARRAYSIZE(message),
        L"[MicBridge] %s failed path=%s win32=%lu\n",
        operation ? operation : L"<unknown>",
        path ? path : L"<none>", error);
    if (SUCCEEDED(formatHr)) {
        OutputDebugStringW(message);
        char utf8[2048] = {};
        const int bytes = WideCharToMultiByte(CP_UTF8, 0, message, -1,
            utf8, static_cast<int>(sizeof(utf8)), nullptr, nullptr);
        if (bytes > 1) AppendBackendDiagnostic(utf8);
    } else {
        OutputDebugStringW(L"[MicBridge] diagnostic logger failure (message formatting failed)\n");
    }
}

static bool Log(const char* fmt, ...) {
    AcquireSRWLockExclusive(&g_logLock);
    bool ok = false;
    wchar_t dir[MAX_PATH], logDir[MAX_PATH], path[MAX_PATH], oldPath[MAX_PATH];
    char line[768] = {};
    SYSTEMTIME st{};
    GetLocalTime(&st);
    int n = _snprintf_s(line, sizeof line, _TRUNCATE, "%04d-%02d-%02d %02d:%02d:%02d.%03d [PID=%lu TID=%lu] ",
        st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds,
        GetCurrentProcessId(), GetCurrentThreadId());
    if (n < 0) n = 0;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line + n, sizeof(line) - static_cast<size_t>(n) - 3, fmt, ap);
    va_end(ap);
    strcat_s(line, "\r\n");

    DataPath(dir, MAX_PATH, L"");
    size_t dirLen = wcslen(dir);
    while (dirLen && (dir[dirLen - 1] == L'\\' || dir[dirLen - 1] == L'/')) dir[--dirLen] = L'\0';

    if (!CreateDirectoryW(dir, nullptr)) {
        const DWORD error = GetLastError();
        if (error != ERROR_ALREADY_EXISTS) {
            LogDebugFailure(L"CreateDirectoryW(ProgramData product root)", dir, error);
            ReleaseSRWLockExclusive(&g_logLock);
            return false;
        }
    }
    DWORD attributes = GetFileAttributesW(dir);
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        const DWORD error = GetLastError();
        LogDebugFailure(L"GetFileAttributesW(ProgramData product root)", dir, error);
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }
    if ((attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
        LogDebugFailure(L"Validate ProgramData product root directory", dir, ERROR_DIRECTORY);
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }

    DataPath(logDir, MAX_PATH, L"Logs");
    if (!CreateDirectoryW(logDir, nullptr)) {
        const DWORD error = GetLastError();
        if (error != ERROR_ALREADY_EXISTS) {
            LogDebugFailure(L"CreateDirectoryW(ProgramData Logs)", logDir, error);
            ReleaseSRWLockExclusive(&g_logLock);
            return false;
        }
    }
    attributes = GetFileAttributesW(logDir);
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        const DWORD error = GetLastError();
        LogDebugFailure(L"GetFileAttributesW(ProgramData Logs)", logDir, error);
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }
    if ((attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
        LogDebugFailure(L"Validate ProgramData Logs directory", logDir, ERROR_DIRECTORY);
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }

    // Record the same APO lifecycle event in the independent backend log.
    // This includes DllGetClassObject, Initialize, Lock/Unlock and status errors.
    AppendBackendDiagnostic(line);

    DataPath(path, MAX_PATH, L"Logs\\MicBridge.log");
    DataPath(oldPath, MAX_PATH, L"Logs\\MicBridge.log.1");

    // Keep a bounded rolling log instead of silently stopping diagnostics at 1 MiB.
    WIN32_FILE_ATTRIBUTE_DATA fad{};
    if (GetFileAttributesExW(path, GetFileExInfoStandard, &fad)) {
        ULARGE_INTEGER size{};
        size.HighPart = fad.nFileSizeHigh;
        size.LowPart = fad.nFileSizeLow;
        if (size.QuadPart > (1ull << 20)) {
            if (!DeleteFileW(oldPath)) {
                const DWORD deleteError = GetLastError();
                if (deleteError != ERROR_FILE_NOT_FOUND)
                    LogDebugFailure(L"DeleteFileW(previous MicBridge.log rotation)", oldPath, deleteError);
            }
            if (!MoveFileExW(path, oldPath, MOVEFILE_REPLACE_EXISTING)) {
                const DWORD error = GetLastError();
                LogDebugFailure(L"MoveFileExW(MicBridge.log rotation)", path, error);
            }
        }
    } else {
        const DWORD error = GetLastError();
        if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND)
            LogDebugFailure(L"GetFileAttributesExW(MicBridge.log)", path, error);
    }

    HANDLE h = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        LogDebugFailure(L"CreateFileW(MicBridge.log)", path, error);
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }

    const DWORD expected = static_cast<DWORD>(strlen(line));
    DWORD written = 0;
    const BOOL writeOk = WriteFile(h, line, expected, &written, nullptr);
    const DWORD writeError = writeOk ? (written == expected ? ERROR_SUCCESS : ERROR_WRITE_FAULT)
                                     : GetLastError();
    ok = writeOk && written == expected;
    CloseHandle(h);
    OutputDebugStringA(line);
    if (!ok)
        LogDebugFailure(L"WriteFile(MicBridge.log)", path, writeError);
    ReleaseSRWLockExclusive(&g_logLock);
    return ok;
}

// ---------------------------------------------------------------- فحص تشخيصي مبكر (قراءة فقط)
static bool ReadRegString(HKEY root, const wchar_t* subKey, const wchar_t* valueName,
                          wchar_t* out, DWORD chars) {
    DWORD bytes = chars * sizeof(wchar_t), type = 0;
    if (RegGetValueW(root, subKey, valueName, RRF_RT_REG_SZ, &type, out, &bytes) != ERROR_SUCCESS) {
        if (chars) out[0] = L'\0';
        return false;
    }
    return true;
}
static bool ReadRegDword(HKEY root, const wchar_t* subKey, const wchar_t* valueName, DWORD* value) {
    DWORD bytes = sizeof(DWORD), type = 0;
    return RegGetValueW(root, subKey, valueName, RRF_RT_REG_DWORD, &type, value, &bytes) == ERROR_SUCCESS;
}
static bool ReadRegMultiStringContains(HKEY root, const wchar_t* subKey,
                                      const wchar_t* valueName, const wchar_t* expected) {
    DWORD bytes = 0, type = 0;
    LONG rc = RegGetValueW(root, subKey, valueName, RRF_RT_REG_MULTI_SZ, &type, nullptr, &bytes);
    if (rc != ERROR_SUCCESS && rc != ERROR_MORE_DATA) return false;
    if (type != REG_MULTI_SZ || bytes < 2 * sizeof(wchar_t)) return false;

    std::vector<wchar_t> values(bytes / sizeof(wchar_t) + 2, L'\0');
    rc = RegGetValueW(root, subKey, valueName, RRF_RT_REG_MULTI_SZ,
                      &type, values.data(), &bytes);
    if (rc != ERROR_SUCCESS || type != REG_MULTI_SZ) return false;

    for (const wchar_t* item = values.data(); *item; item += wcslen(item) + 1) {
        if (_wcsicmp(item, expected) == 0) return true;
    }
    return false;
}
static void RunStartupDiagnostics() {
    wchar_t process[MAX_PATH] = L"<unknown>";
    GetModuleFileNameW(nullptr, process, MAX_PATH);
    Log("=== MicBridge diagnostic session start ===");
    Log("Process image: %ls | PID=%lu", process, GetCurrentProcessId());

    wchar_t dllPath[MAX_PATH] = L"<module unavailable>";
    if (g_module) GetModuleFileNameW(g_module, dllPath, MAX_PATH);
    const DWORD attrs = GetFileAttributesW(dllPath);
    Log("Loaded module: %ls | fileExists=%d", dllPath, attrs != INVALID_FILE_ATTRIBUTES);

    wchar_t clsidKey[160], inprocKey[192], apoKey[192], registeredDll[MAX_PATH] = {};
    swprintf_s(clsidKey, L"SOFTWARE\\Classes\\CLSID\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}");
    swprintf_s(inprocKey, L"%s\\InprocServer32", clsidKey);
    swprintf_s(apoKey, L"SOFTWARE\\Classes\\AudioEngine\\AudioProcessingObjects\\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}");
    const bool comOk = ReadRegString(HKEY_LOCAL_MACHINE, inprocKey, nullptr, registeredDll, MAX_PATH);
    Log("COM InprocServer32: present=%d path=%ls", comOk, comOk ? registeredDll : L"<missing>");
    wchar_t friendly[256] = {};
    DWORD flags = 0;
    const bool friendlyOk = ReadRegString(HKEY_LOCAL_MACHINE, apoKey, L"FriendlyName", friendly, 256);
    const bool flagsOk = ReadRegDword(HKEY_LOCAL_MACHINE, apoKey, L"Flags", &flags);
    wchar_t iid[128] = {};
    const bool iidOk = ReadRegString(HKEY_LOCAL_MACHINE, apoKey, L"APOInterface0", iid, 128);
    Log("AudioEngine registration: FriendlyName=%ls(%d) Flags=%lu(%d) APOInterface0=%ls(%d)",
        friendly, friendlyOk, flags, flagsOk, iid, iidOk);
    if (comOk && _wcsicmp(registeredDll, dllPath) != 0)
        Log("WARNING: registered COM DLL path differs from loaded module path");

    wchar_t ini[MAX_PATH] = {};
    DataPath(ini, MAX_PATH, L"MicBridge.ini");
    const DWORD iniAttrs = GetFileAttributesW(ini);
    Log("Config file: %ls | exists=%d", ini, iniAttrs != INVALID_FILE_ATTRIBUTES);
    if (iniAttrs != INVALID_FILE_ATTRIBUTES) {
        wchar_t enabled[16] = {}, port[16] = {}, sendId[64] = {}, recvId[64] = {};
        GetPrivateProfileStringW(L"Bridge", L"Enabled", L"<default:1>", enabled, 16, ini);
        GetPrivateProfileStringW(L"Bridge", L"Port", L"<default:58710>", port, 16, ini);
        GetPrivateProfileStringW(L"Bridge", L"SendId", L"<default>", sendId, 64, ini);
        GetPrivateProfileStringW(L"Bridge", L"ReceiveId", L"<default>", recvId, 64, ini);
        Log("Config values: Enabled=%ls Port=%ls SendId=%ls ReceiveId=%ls", enabled, port, sendId, recvId);
    }

    // Scan active/inactive capture endpoint FxProperties without changing the registry.
    HKEY capture = nullptr;
    LONG openRc = RegOpenKeyExW(HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture",
        0, KEY_READ, &capture);
    unsigned matched = 0;
    if (openRc == ERROR_SUCCESS) {
        for (DWORD index = 0;; ++index) {
            wchar_t endpoint[256]; DWORD cch = 256;
            LONG enumRc = RegEnumKeyExW(capture, index, endpoint, &cch, nullptr, nullptr, nullptr, nullptr);
            if (enumRc == ERROR_NO_MORE_ITEMS) break;
            if (enumRc != ERROR_SUCCESS) continue;
            wchar_t fxKey[512], effect[128] = {}, association[128] = {};
            swprintf_s(fxKey, L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture\\%s\\FxProperties", endpoint);
            const bool effectOk = ReadRegString(HKEY_LOCAL_MACHINE, fxKey,
                L"{D04E05A6-594B-4FB6-A80D-01AF5EED7D1D},7", effect, 128);
            const bool legacyMatch = effectOk &&
                _wcsicmp(effect, L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}") == 0;
            const bool compositeMatch = ReadRegMultiStringContains(HKEY_LOCAL_MACHINE, fxKey,
                L"{D04E05A6-594B-4FB6-A80D-01AF5EED7D1D},15",
                L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}");
            if (legacyMatch || compositeMatch) {
                DWORD state = 0;
                wchar_t stateKey[512];
                swprintf_s(stateKey, L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture\\%s", endpoint);
                const bool stateOk = ReadRegDword(HKEY_LOCAL_MACHINE, stateKey, L"DeviceState", &state);
                const bool assocOk = ReadRegString(HKEY_LOCAL_MACHINE, fxKey,
                    L"{D04E05A6-594B-4FB6-A80D-01AF5EED7D1D},0", association, 128);
                ++matched;
                Log("APO endpoint match #%u: id=%ls DeviceState=%lu(present=%d) LegacyEFX=%ls(present=%d) CompositeEFXMatch=%d Association=%ls(present=%d)",
                    matched, endpoint, state, stateOk, effectOk ? effect : L"<missing>", effectOk,
                    compositeMatch, assocOk ? association : L"<missing>", assocOk);
            }
        }
        RegCloseKey(capture);
    } else {
        Log("WARNING: cannot enumerate Capture endpoints, registry error=%ld", openRc);
    }
    Log("Capture endpoints registered to this APO: %u", matched);
    if (!matched) Log("WARNING: no Capture endpoint currently references this APO CLSID");
    Log("=== Startup diagnostic checks completed ===");
}

// ---------------------------------------------------------------- الإعدادات
struct Config {
    char sendId[33];
    char recvId[33];
    char bcast[64];
    char bind[64];
    int port;
    bool enabled;
    bool fallback;
    int jitterMs;
};

static void ReadStr(const wchar_t* key, const wchar_t* def, const wchar_t* ini, char* out, size_t max) {
    wchar_t w[128];
    GetPrivateProfileStringW(L"Bridge", key, def, w, 128, ini);
    char tmp[256] = {};
    WideCharToMultiByte(CP_UTF8, 0, w, -1, tmp, sizeof tmp - 1, nullptr, nullptr);
    strncpy_s(out, max + 1, tmp, max);
}

static void LoadConfig(Config& c) {
    wchar_t ini[MAX_PATH];
    DataPath(ini, MAX_PATH, L"MicBridge.ini");
    memset(&c, 0, sizeof c);
    ReadStr(L"SendId", L"APO_MIC_RAW", ini, c.sendId, 32);
    ReadStr(L"ReceiveId", L"APO_MIC_FX", ini, c.recvId, 32);
    ReadStr(L"BroadcastAddress", L"127.255.255.255", ini, c.bcast, 63);
    ReadStr(L"BindAddress", L"0.0.0.0", ini, c.bind, 63);
    c.port = (int)GetPrivateProfileIntW(L"Bridge", L"Port", 58710, ini);
    c.enabled = GetPrivateProfileIntW(L"Bridge", L"Enabled", 1, ini) != 0;
    c.fallback = GetPrivateProfileIntW(L"Bridge", L"Fallback", 1, ini) != 0;
    c.jitterMs = (int)GetPrivateProfileIntW(L"Bridge", L"JitterBufferMs", 40, ini);
    if (c.jitterMs < 10) c.jitterMs = 10;
    if (c.jitterMs > 500) c.jitterMs = 500;
}

#pragma pack(push, 1)
struct ReaHdr {
    char magic[4];
    uint32_t size;
    char id[32];
    uint8_t ch;
    uint32_t sr;
    uint16_t bytes;
};
#pragma pack(pop)
static_assert(sizeof(ReaHdr) == 47, "ReaStream header must be 47 bytes");

// ---------------------------------------------------------------- تسجيل الـ APO
static const APO_REG_PROPERTIES* RegProps() {
    static const APO_REG_PROPERTIES p = [] {
        APO_REG_PROPERTIES value{};
        value.clsid = CLSID_MicBridgeAPO;
        value.Flags = (APO_FLAG)(APO_FLAG_SAMPLESPERFRAME_MUST_MATCH | APO_FLAG_FRAMESPERSECOND_MUST_MATCH |
                             APO_FLAG_BITSPERSAMPLE_MUST_MATCH | APO_FLAG_INPLACE);
        wcscpy_s(value.szFriendlyName, L"MicBridge APO");
        wcscpy_s(value.szCopyrightInfo, L"MicBridge APO");
        value.u32MajorVersion = 1;
        value.u32MinorVersion = 0;
        value.u32MinInputConnections = 1;
        value.u32MaxInputConnections = 1;
        value.u32MinOutputConnections = 1;
        value.u32MaxOutputConnections = 1;
        value.u32MaxInstances = 0xFFFFFFFF;
        value.u32NumAPOInterfaces = 1;
        value.iidAPOInterfaceList[0] = __uuidof(IAudioProcessingObject);
        return value;
    }();
    return &p;
}

// ---------------------------------------------------------------- تشخيص Float32 للسجل فقط؛ التفاوض الفعلي يستخدم AudioFormatFailureReason.
static const char* Float32FailureReason(IAudioMediaType* t) {
    if (!t) return "media type is null";
    const WAVEFORMATEX* w = t->GetAudioFormat();
    if (!w) return "GetAudioFormat returned null";
    if (w->wBitsPerSample != 32) return "bitsPerSample is not 32";
    if (w->nChannels == 0) return "channel count is zero";
    if (w->nChannels > 8) return "channel count exceeds 8";
    if (w->nSamplesPerSec < mb::kMinRate || w->nSamplesPerSec > mb::kMaxRate)
        return "sample rate outside MicBridge supported range";
    if (w->nBlockAlign != w->nChannels * sizeof(float)) return "blockAlign does not match Float32 channel layout";
    if (w->nAvgBytesPerSec != w->nSamplesPerSec * w->nBlockAlign)
        return "avgBytesPerSec does not match sampleRate*blockAlign";
    if (w->wFormatTag == WAVE_FORMAT_IEEE_FLOAT)
        return w->cbSize == 0 ? nullptr : "IEEE_FLOAT cbSize is not zero";
    if (w->wFormatTag == WAVE_FORMAT_EXTENSIBLE) {
        if (w->cbSize < 22) return "EXTENSIBLE cbSize is smaller than 22";
        static const GUID kFloat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
        const WAVEFORMATEXTENSIBLE* e = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(w);
        if (!IsEqualGUID(e->SubFormat, kFloat)) return "EXTENSIBLE SubFormat is not IEEE_FLOAT";
        if (e->Samples.wValidBitsPerSample != 32) return "validBitsPerSample is not 32";
        if (e->dwChannelMask) {
            DWORD mask = e->dwChannelMask; UINT32 count = 0;
            while (mask) { count += (mask & 1u); mask >>= 1; }
            if (count != w->nChannels) return "channelMask population does not equal channel count";
        }
        return nullptr;
    }
    return "formatTag is neither IEEE_FLOAT nor EXTENSIBLE";
}
static const char* AudioFormatFailureReason(IAudioMediaType* t) {
    if (!t) return "media type is null";
    mb_audio::Format format{};
    return mb_audio::Describe(t->GetAudioFormat(), format)
        ? nullptr : "unsupported or malformed PCM/IEEE-float format";
}
static bool IsSupportedAudioFormat(IAudioMediaType* t) {
    return AudioFormatFailureReason(t) == nullptr;
}
static bool SameAudioFormat(IAudioMediaType* a, IAudioMediaType* b) {
    if (!a || !b) return false;
    mb_audio::Format x{}, y{};
    const WAVEFORMATEX* wx = a->GetAudioFormat();
    const WAVEFORMATEX* wy = b->GetAudioFormat();
    if (!mb_audio::Describe(wx, x) || !mb_audio::Describe(wy, y)) return false;
    return x.kind == y.kind && x.channels == y.channels &&
        x.containerBits == y.containerBits && x.validBits == y.validBits &&
        x.sampleRate == y.sampleRate && x.blockAlign == y.blockAlign &&
        x.avgBytesPerSec == y.avgBytesPerSec && x.channelMask == y.channelMask &&
        x.extensible == y.extensible;
}
static DWORD ChannelMask(IAudioMediaType* t) {
    const WAVEFORMATEX* w = t ? t->GetAudioFormat() : nullptr;
    if (w && w->wFormatTag == WAVE_FORMAT_EXTENSIBLE && w->cbSize >= 22)
        return reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(w)->dwChannelMask;
    return 0;
}
static bool SameLayout(IAudioMediaType* a, IAudioMediaType* b) {
    if (!a || !b) return false;
    const WAVEFORMATEX* x = a->GetAudioFormat();
    const WAVEFORMATEX* y = b->GetAudioFormat();
    return x && y && x->nSamplesPerSec == y->nSamplesPerSec && x->nChannels == y->nChannels &&
           x->wBitsPerSample == y->wBitsPerSample && x->nBlockAlign == y->nBlockAlign &&
           x->nAvgBytesPerSec == y->nAvgBytesPerSec && ChannelMask(a) == ChannelMask(b);
}
static void LogMediaType(const char* stage, IAudioMediaType* type, HRESULT hr) {
    const WAVEFORMATEX* wf = type ? type->GetAudioFormat() : nullptr;
    if (!wf) { Log("%s hr=0x%08X format=null", stage, (unsigned)hr); return; }
    const char* reason = Float32FailureReason(type);
    if (wf->wFormatTag == WAVE_FORMAT_EXTENSIBLE && wf->cbSize >= 22) {
        const WAVEFORMATEXTENSIBLE* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(wf);
        wchar_t subFormat[40] = {};
        StringFromGUID2(ext->SubFormat, subFormat, ARRAYSIZE(subFormat));
        Log("%s hr=0x%08X tag=%u rate=%u ch=%u bits=%u block=%u avg=%u cb=%u subtype=%ls validBits=%u channelMask=0x%08X float32Reason=%s",
            stage, (unsigned)hr, wf->wFormatTag, wf->nSamplesPerSec, wf->nChannels,
            wf->wBitsPerSample, wf->nBlockAlign, wf->nAvgBytesPerSec, wf->cbSize,
            subFormat, ext->Samples.wValidBitsPerSample, ext->dwChannelMask,
            reason ? reason : "accepted");
    } else {
        Log("%s hr=0x%08X tag=%u rate=%u ch=%u bits=%u block=%u avg=%u cb=%u float32Reason=%s",
            stage, (unsigned)hr, wf->wFormatTag, wf->nSamplesPerSec, wf->nChannels,
            wf->wBitsPerSample, wf->nBlockAlign, wf->nAvgBytesPerSec, wf->cbSize,
            reason ? reason : "accepted");
    }
}
static const char* LayoutMismatchReason(IAudioMediaType* a, IAudioMediaType* b) {
    if (!a || !b) return "one of the media types is null";
    const WAVEFORMATEX* x = a->GetAudioFormat();
    const WAVEFORMATEX* y = b->GetAudioFormat();
    if (!x || !y) return "one of GetAudioFormat results is null";
    if (x->nSamplesPerSec != y->nSamplesPerSec) return "sample rates differ";
    if (x->nChannels != y->nChannels) return "channel counts differ";
    if (x->wBitsPerSample != y->wBitsPerSample) return "bit depths differ";
    if (x->nBlockAlign != y->nBlockAlign) return "blockAlign values differ";
    if (x->nAvgBytesPerSec != y->nAvgBytesPerSec) return "avgBytesPerSec values differ";
    if (ChannelMask(a) != ChannelMask(b)) return "channel masks differ";
    return nullptr;
}

// ---------------------------------------------------------------- الـ APO
class MicBridgeAPO : public CBaseAudioProcessingObject,
                     public IAudioSystemEffects2 {
    class NonDelegatingUnknown final : public IUnknown {
    public:
        explicit NonDelegatingUnknown(MicBridgeAPO* owner) : m_owner(owner) {}
        STDMETHOD(QueryInterface)(REFIID iid, void** ppv) override {
            return m_owner->NonDelegatingQueryInterface(iid, ppv);
        }
        STDMETHOD_(ULONG, AddRef)() override { return m_owner->NonDelegatingAddRef(); }
        STDMETHOD_(ULONG, Release)() override { return m_owner->NonDelegatingRelease(); }
    private:
        MicBridgeAPO* m_owner;
    };

public:
    explicit MicBridgeAPO(IUnknown* outer = nullptr)
        : CBaseAudioProcessingObject(RegProps()),
          m_outer(outer), m_nonDelegatingUnknown(this) {
        const long live = ++g_objects;
        Log("APO object CONSTRUCT instance=%ld object=%p outer=%p aggregation=%d liveObjects=%ld",
            m_instanceId, this, outer, outer != nullptr, live);
    }
    virtual ~MicBridgeAPO() {
        Log("APO object DESTRUCT begin instance=%ld object=%p ref=%ld liveObjectsBefore=%ld",
            m_instanceId, this, m_ref.load(), g_objects.load());
        StopBridge();
        const long live = --g_objects;
        Log("APO object DESTRUCT complete instance=%ld object=%p liveObjects=%ld",
            m_instanceId, this, live);
    }

    // Public interface IUnknown delegates identity and lifetime to the outer
    // object when aggregated. The inner unknown remains non-delegating.
    STDMETHOD(QueryInterface)(REFIID iid, void** ppv) override {
        if (m_outer) return m_outer->QueryInterface(iid, ppv);
        return NonDelegatingQueryInterface(iid, ppv);
    }
    STDMETHOD_(ULONG, AddRef)() override {
        return m_outer ? m_outer->AddRef() : NonDelegatingAddRef();
    }
    STDMETHOD_(ULONG, Release)() override {
        return m_outer ? m_outer->Release() : NonDelegatingRelease();
    }

private:
    friend class Factory;

    HRESULT NonDelegatingQueryInterface(REFIID iid, void** ppv) {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (iid == __uuidof(IUnknown)) {
            *ppv = static_cast<IUnknown*>(&m_nonDelegatingUnknown);            NonDelegatingAddRef();
        } else if (iid == __uuidof(IAudioProcessingObject)) {
            *ppv = static_cast<IAudioProcessingObject*>(this);
            AddRef();
        } else if (iid == __uuidof(IAudioProcessingObjectRT)) {
            *ppv = static_cast<IAudioProcessingObjectRT*>(this);
            AddRef();
        } else if (iid == __uuidof(IAudioProcessingObjectConfiguration)) {
            *ppv = static_cast<IAudioProcessingObjectConfiguration*>(this);
            AddRef();
        } else if (iid == __uuidof(IAudioSystemEffects2)) {
            *ppv = static_cast<IAudioSystemEffects2*>(this);
            AddRef();
        } else if (iid == __uuidof(IAudioSystemEffects)) {
            *ppv = static_cast<IAudioSystemEffects*>(this);
            AddRef();
        }
        wchar_t iidText[40] = {};
        StringFromGUID2(iid, iidText, ARRAYSIZE(iidText));
        const HRESULT hr = *ppv ? S_OK : E_NOINTERFACE;
        Log("APO instance=%ld NonDelegatingQueryInterface iid=%ls hr=0x%08X innerRef=%ld",
            m_instanceId, iidText, (unsigned)hr, m_ref.load());
        return hr;
    }
    ULONG NonDelegatingAddRef() {
        const long refs = ++m_ref;
        Log("APO instance=%ld NonDelegatingAddRef ref=%ld", m_instanceId, refs);
        return (ULONG)refs;
    }
    ULONG NonDelegatingRelease() {
        const long refs = --m_ref;
        Log("LIFETIME event=RELEASE instance=%ld object=%p innerRef=%ld liveObjects=%ld",
            m_instanceId, this, refs, g_objects.load());
        if (refs == 0) {
            PVOID frames[8] = {};
            const USHORT count = RtlCaptureStackBackTrace(1, ARRAYSIZE(frames), frames, nullptr);
            Log("LIFETIME event=FINAL_RELEASE instance=%ld object=%p reason=COM reference count reached zero stackFrames=%u initialized=%d locked=%d active=%d sendStartup=%d recvStartup=%d",
                m_instanceId, this, (unsigned)count, m_initialized, m_locked,
                m_active.load(std::memory_order_acquire),
                m_sendStartup.load(std::memory_order_acquire),
                m_recvStartup.load(std::memory_order_acquire));
            for (USHORT i = 0; i < count; ++i) {
                MEMORY_BASIC_INFORMATION mbi{};
                wchar_t modulePath[MAX_PATH] = L"<unmapped>";
                if (VirtualQuery(frames[i], &mbi, sizeof(mbi)) == sizeof(mbi) && mbi.AllocationBase)
                    GetModuleFileNameW((HMODULE)mbi.AllocationBase, modulePath, ARRAYSIZE(modulePath));
                Log("LIFETIME event=FINAL_RELEASE_CALLER instance=%ld frame=%u address=%p module=%ls",
                    m_instanceId, (unsigned)i, frames[i], modulePath);
            }
            delete this;
        }
        return (ULONG)refs;
    }

public:

    // IAudioProcessingObject (كانت في الفئة الأساسية، ننفذها بأنفسنا)
    STDMETHOD(Reset)() override {
        // Defer state changes to each owning thread: Reset may race with APOProcess
        // and the UDP receive worker. No shared SPSC indices are reset here.
        m_resetProcessRequested.store(true, std::memory_order_release);
        m_resetRecvRequested.store(true, std::memory_order_release);
        return S_OK;
    }
    STDMETHOD(GetLatency)(HNSTIME* pTime) override {
        if (!pTime) return E_POINTER;
        *pTime = m_latencyHns.load(std::memory_order_acquire);
        return S_OK;
    }
    STDMETHOD(GetRegistrationProperties)(APO_REG_PROPERTIES** ppRegProps) override {
        Log("APO instance=%ld GetRegistrationProperties ENTER", m_instanceId);
        if (!ppRegProps) {
            Log("APO instance=%ld GetRegistrationProperties REJECT reason=null output pointer", m_instanceId);
            return E_POINTER;
        }
        *ppRegProps = static_cast<APO_REG_PROPERTIES*>(CoTaskMemAlloc(sizeof(APO_REG_PROPERTIES)));
        if (!*ppRegProps) {
            Log("APO instance=%ld GetRegistrationProperties REJECT reason=CoTaskMemAlloc failed", m_instanceId);
            return E_OUTOFMEMORY;
        }
        memcpy(*ppRegProps, RegProps(), sizeof(APO_REG_PROPERTIES));
        Log("APO instance=%ld GetRegistrationProperties COMPLETE result=S_OK", m_instanceId);
        return S_OK;
    }
    STDMETHOD(Initialize)(UINT32 cbDataSize, BYTE* pbyData) override {
        Log("APO instance=%ld Initialize ENTER object=%p cbDataSize=%u payload=%p alreadyInitialized=%d",
            m_instanceId, this, cbDataSize, pbyData, m_initialized);
        if (cbDataSize != 0 && !pbyData) {
            Log("APO instance=%ld Initialize REJECT reason=null payload cbDataSize=%u", m_instanceId, cbDataSize);
            return E_POINTER;
        }
        if (m_initialized) {
            Log("APO instance=%ld Initialize REJECT reason=already initialized", m_instanceId);
            return APOERR_ALREADY_INITIALIZED;
        }
        // A zero-length payload remains accepted for legacy COM/unit tests. When
        // Windows supplies system-effects context, use its device collection to
        // identify the endpoint that owns this APO instance. Never enumerate or
        // select endpoints from inside the APO.
        if (cbDataSize != 0) {
            if (cbDataSize < sizeof(APOInitBaseStruct)) {
                Log("APO instance=%ld Initialize REJECT reason=payload too small cbDataSize=%u", m_instanceId, cbDataSize);
                return E_INVALIDARG;
            }
            const auto* base = reinterpret_cast<const APOInitBaseStruct*>(pbyData);
            wchar_t initClsid[40] = {};
            StringFromGUID2(base->clsid, initClsid, ARRAYSIZE(initClsid));
            Log("APO instance=%ld Initialize payload header cbSize=%u clsid=%ls",
                m_instanceId, base->cbSize, initClsid);
            if (base->cbSize < sizeof(APOInitBaseStruct) || base->cbSize != cbDataSize ||
                !IsEqualCLSID(base->clsid, CLSID_MicBridgeAPO)) {
                Log("APO instance=%ld Initialize REJECT reason=invalid base header cbSize=%u payload=%u clsidMatch=%d",
                    m_instanceId, base->cbSize, cbDataSize, IsEqualCLSID(base->clsid, CLSID_MicBridgeAPO));
                return E_INVALIDARG;
            }

            // Match known Windows payload sizes exactly. In particular, do not
            // interpret a newer system-effects structure as v2: Windows 11's v3
            // layout changes pointer members before pDeviceCollection.
            const bool isSystemEffectsV1 = cbDataSize == sizeof(APOInitSystemEffects);
            const bool isSystemEffectsV2 = cbDataSize == sizeof(APOInitSystemEffects2);
            m_bridgeActivationAllowed = isSystemEffectsV1 || isSystemEffectsV2;
            if (isSystemEffectsV1 || isSystemEffectsV2) {
                IMMDeviceCollection* deviceCollection = isSystemEffectsV2
                    ? reinterpret_cast<const APOInitSystemEffects2*>(pbyData)->pDeviceCollection
                    : reinterpret_cast<const APOInitSystemEffects*>(pbyData)->pDeviceCollection;
                m_hasSystemEffectsContext = true;
                if (!deviceCollection) {
                    Log("APO instance=%ld Initialize system-effects context has null device collection",
                        m_instanceId);
                } else {
                    UINT deviceCount = 0;
                    const HRESULT countHr = deviceCollection->GetCount(&deviceCount);
                    Log("APO instance=%ld Initialize device collection GetCount hr=0x%08X count=%u",
                        m_instanceId, (unsigned)countHr, SUCCEEDED(countHr) ? deviceCount : 0);
                    if (SUCCEEDED(countHr) && deviceCount == 1) {
                        // Publish an endpoint only when the Windows-supplied context
                        // identifies exactly one device. Never guess by taking the last
                        // member of a multi-device collection.
                        IMMDevice* endpoint = nullptr;
                        const HRESULT itemHr = deviceCollection->Item(0, &endpoint);
                        Log("APO instance=%ld Initialize single-endpoint collection Item index=0 hr=0x%08X",
                            m_instanceId, (unsigned)itemHr);
                        if (SUCCEEDED(itemHr) && endpoint) {
                            LPWSTR endpointId = nullptr;
                            const HRESULT idHr = endpoint->GetId(&endpointId);
                            if (SUCCEEDED(idHr) && endpointId && endpointId[0]) {
                                const HRESULT copyHr = StringCchCopyW(
                                    m_endpointId, ARRAYSIZE(m_endpointId), endpointId);
                                m_hasEndpointId = SUCCEEDED(copyHr);
                                Log("APO instance=%ld Initialize endpoint GetId hr=0x%08X copyHr=0x%08X endpointId=%ls",
                                    m_instanceId, (unsigned)idHr, (unsigned)copyHr,
                                    m_hasEndpointId ? m_endpointId : L"<too long>");
                            } else {
                                Log("APO instance=%ld Initialize endpoint GetId hr=0x%08X returned=%ls",
                                    m_instanceId, (unsigned)idHr,
                                    endpointId ? endpointId : L"<null>");
                            }
                            if (endpointId) CoTaskMemFree(endpointId);
                            endpoint->Release();
                        } else if (endpoint) {
                            endpoint->Release();
                        }
                    } else if (SUCCEEDED(countHr)) {
                        Log("APO instance=%ld Initialize endpoint identity unavailable: device collection count=%u (expected exactly one)",
                            m_instanceId, deviceCount);
                    }
                }

                if (isSystemEffectsV2) {
                    const auto* systemInit2 = reinterpret_cast<const APOInitSystemEffects2*>(pbyData);
                    m_audioProcessingMode = systemInit2->AudioProcessingMode;
                    m_discoveryOnly = systemInit2->InitializeForDiscoveryOnly != FALSE;
                    wchar_t modeText[40] = {};
                    StringFromGUID2(m_audioProcessingMode, modeText, ARRAYSIZE(modeText));
                    Log("APO instance=%ld Initialize system-effects v2 mode=%ls discoveryOnly=%d endpointIdAvailable=%d",
                        m_instanceId, modeText, m_discoveryOnly, m_hasEndpointId);
                } else {
                    Log("APO instance=%ld Initialize system-effects v1 context endpointIdAvailable=%d",
                        m_instanceId, m_hasEndpointId);
                }
            } else {
                Log("APO instance=%ld Initialize base-only or unrecognized payload; endpoint context unavailable cbSize=%u payload=%u",
                    m_instanceId, base->cbSize, cbDataSize);
            }
        }
        m_initialized = true;
        m_bIsInitialized = true;
        Log("APO instance=%ld Initialize SUCCEEDED cbDataSize=%u endpointIdAvailable=%d discoveryOnly=%d",
            m_instanceId, cbDataSize, m_hasEndpointId, m_discoveryOnly);
        return S_OK;
    }
    STDMETHOD(IsInputFormatSupported)(IAudioMediaType* pOut, IAudioMediaType* pReq,
                                      IAudioMediaType** ppSupported) override {
        Log("APO instance=%ld IsInputFormatSupported ENTER requestedInput=%p currentOutput=%p",
            m_instanceId, pReq, pOut);
        if (!pReq || !ppSupported) {
            Log("APO instance=%ld IsInputFormatSupported REJECT reason=%s", m_instanceId,
                !pReq ? "requested input is null" : "supported-format output pointer is null");
            return E_POINTER;
        }
        *ppSupported = nullptr;
        LogMediaType("IsInputFormatSupported requested-input", pReq, S_OK);
        if (pOut) LogMediaType("IsInputFormatSupported current-output", pOut, S_OK);
        const char* inputReason = AudioFormatFailureReason(pReq);
        const char* outputReason = pOut ? AudioFormatFailureReason(pOut) : nullptr;
        const char* layoutReason = pOut ? LayoutMismatchReason(pOut, pReq) : nullptr;
        if (!layoutReason && pOut && !SameAudioFormat(pOut, pReq))
            layoutReason = "input/output sample encoding differs";
        if (inputReason || outputReason || layoutReason) {
            Log("APO instance=%ld IsInputFormatSupported REJECT inputReason=%s outputReason=%s layoutReason=%s",
                m_instanceId, inputReason ? inputReason : "none",
                outputReason ? outputReason : "none", layoutReason ? layoutReason : "none");
            return APOERR_FORMAT_NOT_SUPPORTED;
        }
        *ppSupported = pReq; pReq->AddRef();
        Log("APO instance=%ld IsInputFormatSupported ACCEPT requested input format", m_instanceId);
        return S_OK;
    }
    STDMETHOD(IsOutputFormatSupported)(IAudioMediaType* pIn, IAudioMediaType* pReq,
                                       IAudioMediaType** ppSupported) override {
        Log("APO instance=%ld IsOutputFormatSupported ENTER requestedOutput=%p currentInput=%p",
            m_instanceId, pReq, pIn);
        if (!pReq || !ppSupported) {
            Log("APO instance=%ld IsOutputFormatSupported REJECT reason=%s", m_instanceId,
                !pReq ? "requested output is null" : "supported-format output pointer is null");
            return E_POINTER;
        }
        *ppSupported = nullptr;
        LogMediaType("IsOutputFormatSupported requested-output", pReq, S_OK);
        if (pIn) LogMediaType("IsOutputFormatSupported current-input", pIn, S_OK);
        const char* outputReason = AudioFormatFailureReason(pReq);
        const char* inputReason = pIn ? AudioFormatFailureReason(pIn) : nullptr;
        const char* layoutReason = pIn ? LayoutMismatchReason(pIn, pReq) : nullptr;
        if (!layoutReason && pIn && !SameAudioFormat(pIn, pReq))
            layoutReason = "input/output sample encoding differs";
        if (outputReason || inputReason || layoutReason) {
            Log("APO instance=%ld IsOutputFormatSupported REJECT outputReason=%s inputReason=%s layoutReason=%s",
                m_instanceId, outputReason ? outputReason : "none",
                inputReason ? inputReason : "none", layoutReason ? layoutReason : "none");
            return APOERR_FORMAT_NOT_SUPPORTED;
        }
        *ppSupported = pReq; pReq->AddRef();
        Log("APO instance=%ld IsOutputFormatSupported ACCEPT requested output format", m_instanceId);
        return S_OK;
    }
    STDMETHOD(GetInputChannelCount)(UINT32* pCount) override {
        if (!pCount) return E_POINTER;
        *pCount = m_ch;
        return S_OK;
    }
    // IAudioSystemEffects2
    STDMETHOD(GetEffectsList)(LPGUID* ppEffectsIds, UINT* pcEffects, HANDLE Event) override {
        UNREFERENCED_PARAMETER(Event);
        Log("APO instance=%ld GetEffectsList ENTER", m_instanceId);
        if (!ppEffectsIds || !pcEffects) {
            Log("APO instance=%ld GetEffectsList REJECT reason=null output pointer", m_instanceId);
            return E_POINTER;
        }
        *ppEffectsIds = nullptr;
        *pcEffects = 0;
        Log("APO instance=%ld GetEffectsList COMPLETE effects=0 result=S_OK", m_instanceId);
        return S_OK;
    }

    // IAudioProcessingObjectRT
    STDMETHOD_(UINT32, CalcInputFrames)(UINT32 outFrames) override { return outFrames; }
    STDMETHOD_(UINT32, CalcOutputFrames)(UINT32 inFrames) override { return inFrames; }

    // IAudioProcessingObjectConfiguration
    STDMETHOD(LockForProcess)(UINT32 nIn, APO_CONNECTION_DESCRIPTOR** ppIn, UINT32 nOut,
                              APO_CONNECTION_DESCRIPTOR** ppOut) override {
        Log("APO instance=%ld LockForProcess ENTER inConnections=%u outConnections=%u initialized=%d locked=%d",
            m_instanceId, nIn, nOut, m_initialized, m_locked);
        if (nIn != 1 || nOut != 1) {
            Log("APO instance=%ld LockForProcess REJECT reason=connection-count in=%u out=%u expected=1/1",
                m_instanceId, nIn, nOut);
            return APOERR_NUM_CONNECTIONS_INVALID;
        }
        if (!ppIn || !ppOut || !ppIn[0] || !ppOut[0] || !ppIn[0]->pFormat || !ppOut[0]->pFormat) {
            Log("APO instance=%ld LockForProcess REJECT reason=null connection descriptor or media format", m_instanceId);
            return E_POINTER;
        }
        if (!m_initialized || m_locked) {
            Log("APO instance=%ld LockForProcess REJECT reason=state initialized=%d locked=%d",
                m_instanceId, m_initialized, m_locked);
            return E_UNEXPECTED;
        }
        LogMediaType("LockForProcess input-format received", ppIn[0]->pFormat, S_OK);
        LogMediaType("LockForProcess output-format received", ppOut[0]->pFormat, S_OK);
        const WAVEFORMATEX* iw=ppIn[0]->pFormat->GetAudioFormat(); const WAVEFORMATEX* ow=ppOut[0]->pFormat->GetAudioFormat();
        UINT32 fi=ppIn[0]->u32MaxFrameCount, fo=ppOut[0]->u32MaxFrameCount;
        const char* inputReason = AudioFormatFailureReason(ppIn[0]->pFormat);
        const char* outputReason = AudioFormatFailureReason(ppOut[0]->pFormat);
        const bool rateMismatch = iw && ow && iw->nSamplesPerSec != ow->nSamplesPerSec;
        const bool channelMismatch = iw && ow && iw->nChannels != ow->nChannels;
        const char* layoutMismatchReason = LayoutMismatchReason(ppIn[0]->pFormat, ppOut[0]->pFormat);
        if (!layoutMismatchReason && !SameAudioFormat(ppIn[0]->pFormat, ppOut[0]->pFormat))
            layoutMismatchReason = "in-place input/output sample encoding differs";
        mb_audio::Format negotiatedFormat{};
        const bool invalidFormat = !mb_audio::Describe(iw, negotiatedFormat);
        const bool invalidFrames = fi == 0 || fi > 16384 || fo < fi || fo > 16384;
        if (!iw || !ow || inputReason || outputReason || invalidFormat || rateMismatch || channelMismatch ||
            layoutMismatchReason || (iw && (iw->nChannels == 0 || iw->nChannels > 8)) || invalidFrames) {
            Log("APO instance=%ld LockForProcess REJECT inputReason=%s outputReason=%s rateMismatch=%d channelMismatch=%d layoutMismatch=%s invalidFrames=%d in=%u/%u/%u out=%u/%u/%u",
                m_instanceId, inputReason ? inputReason : "none",
                outputReason ? outputReason : "none", rateMismatch, channelMismatch,
                layoutMismatchReason ? layoutMismatchReason : "none", invalidFrames,
                iw ? iw->nSamplesPerSec : 0, iw ? iw->nChannels : 0, fi,
                ow ? ow->nSamplesPerSec : 0, ow ? ow->nChannels : 0, fo);
            return APOERR_FORMAT_NOT_SUPPORTED;
        }
        UNCOMPRESSEDAUDIOFORMAT baseInputFormat{};
        UNCOMPRESSEDAUDIOFORMAT baseOutputFormat{};
        const HRESULT baseInputFormatHr = ppIn[0]->pFormat->GetUncompressedAudioFormat(&baseInputFormat);
        const HRESULT baseOutputFormatHr = ppOut[0]->pFormat->GetUncompressedAudioFormat(&baseOutputFormat);
        Log("APO instance=%ld CBase preflight inputHr=0x%08X outputHr=0x%08X inputGuid=%08lX channels=%lu bytes=%lu valid=%lu rate=%.3f mask=0x%08lX outputGuid=%08lX channels=%lu bytes=%lu valid=%lu rate=%.3f mask=0x%08lX",
            m_instanceId, (unsigned)baseInputFormatHr, (unsigned)baseOutputFormatHr,
            baseInputFormat.guidFormatType.Data1, baseInputFormat.dwSamplesPerFrame,
            baseInputFormat.dwBytesPerSampleContainer, baseInputFormat.dwValidBitsPerSample,
            baseInputFormat.fFramesPerSecond, baseInputFormat.dwChannelMask,
            baseOutputFormat.guidFormatType.Data1, baseOutputFormat.dwSamplesPerFrame,
            baseOutputFormat.dwBytesPerSampleContainer, baseOutputFormat.dwValidBitsPerSample,
            baseOutputFormat.fFramesPerSecond, baseOutputFormat.dwChannelMask);
        const HRESULT baseLockHr = CBaseAudioProcessingObject::LockForProcess(nIn, ppIn, nOut, ppOut);
        if (FAILED(baseLockHr)) {
            Log("APO instance=%ld LockForProcess base-class validation failed hr=0x%08X",
                m_instanceId, (unsigned)baseLockHr);
            return baseLockHr;
        }
        try {
            const size_t sampleCapacity = static_cast<size_t>(fi) * negotiatedFormat.channels;
            m_floatInput.assign(sampleCapacity, 0.0f);
            m_floatOutput.assign(sampleCapacity, 0.0f);
        } catch (...) {
            m_floatInput.clear();
            m_floatOutput.clear();
            CBaseAudioProcessingObject::UnlockForProcess();
            Log("APO instance=%ld LockForProcess REJECT reason=Float32 scratch allocation failed", m_instanceId);
            return E_OUTOFMEMORY;
        }
        m_audioFormat = negotiatedFormat;
        m_rate=iw->nSamplesPerSec; m_ch=iw->nChannels; m_maxFrames=fi; m_locked=true;
        m_apoReady.store(true, std::memory_order_release);
        Log("APO instance=%ld LockForProcess ACCEPT rate=%u ch=%u bits=%u frames=%u discoveryOnly=%d",
            m_instanceId, m_rate, m_ch, iw->wBitsPerSample, m_maxFrames, m_discoveryOnly);
        if (m_discoveryOnly || !m_bridgeActivationAllowed) {
            Log("APO instance=%ld LockForProcess bridge startup skipped: %s",
                m_instanceId, m_discoveryOnly ? "discovery-only instance" :
                    "unrecognized initialization payload; fail-closed");
        } else {
            StartBridge();
        }
        Log("APO instance=%ld LockForProcess COMPLETE result=S_OK", m_instanceId);
        return S_OK;
    }
    STDMETHOD(UnlockForProcess)(void) override {
        Log("APO instance=%ld UnlockForProcess ENTER locked=%d", m_instanceId, m_locked);
        if (!m_locked) {
            Log("APO instance=%ld UnlockForProcess no-op reason=not locked", m_instanceId);
            return S_OK;
        }
        m_apoReady.store(false, std::memory_order_release);
        m_lastInputTick.store(0, std::memory_order_release);
        StopBridge();
        m_floatInput.clear();
        m_floatOutput.clear();
        m_maxFrames = 0;
        Log("APOProcess summary: calls=%llu frames=%llu silentCalls=%llu invalidCalls=%llu underruns=%u overruns=%u primings=%u",
            (unsigned long long)m_processCalls.load(), (unsigned long long)m_processFrames.load(),
            (unsigned long long)m_silentCalls.load(), (unsigned long long)m_invalidCalls.load(),
            m_blender.underruns(), m_blender.overruns(), m_blender.primings());
        m_locked=false;
        const HRESULT baseUnlockHr = CBaseAudioProcessingObject::UnlockForProcess();
        Log("APO instance=%ld UnlockForProcess COMPLETE baseHr=0x%08X", m_instanceId, (unsigned)baseUnlockHr);
        return baseUnlockHr;
    }

    // IAudioProcessingObjectRT
    STDMETHOD_(void, APOProcess)(UINT32 nIn, APO_CONNECTION_PROPERTY** ppIn, UINT32 nOut,
                                 APO_CONNECTION_PROPERTY** ppOut) override {
        // Keep the real-time callback free of diagnostic file I/O.
        // UnlockForProcess reports aggregate counters on the control path.
        ++m_processCalls;
        if (nIn < 1 || nOut < 1 || !ppIn || !ppOut || !ppIn[0] || !ppOut[0]) { ++m_invalidCalls; ++m_processRejectConnection; m_lastProcessReject.store(1, std::memory_order_relaxed); return; }
        APO_CONNECTION_PROPERTY* in = ppIn[0];
        APO_CONNECTION_PROPERTY* out = ppOut[0];
        if (!in || !out) { ++m_invalidCalls; ++m_processRejectConnection; m_lastProcessReject.store(1, std::memory_order_relaxed); return; }

        // BUFFER_INVALID is not silence and its sample memory must not be read.
        // Match the SYSVAD APO contract: leave the output connection untouched.
        if (in->u32BufferFlags == BUFFER_INVALID) {
            ++m_invalidCalls; ++m_processRejectBufferInvalid;
            m_lastProcessReject.store(2, std::memory_order_relaxed);
            return;
        }
        if (in->u32BufferFlags != BUFFER_VALID && in->u32BufferFlags != BUFFER_SILENT) {
            ++m_invalidCalls; ++m_processRejectBufferFlags;
            m_lastProcessReject.store(3, std::memory_order_relaxed);
            return;
        }
        if (!in->pBuffer || !out->pBuffer) { ++m_invalidCalls; ++m_processRejectNullBuffer;
            m_lastProcessReject.store(4, std::memory_order_relaxed); return; }
        const UINT32 frames = in->u32ValidFrameCount;
        const uint32_t ch = m_ch;
        const bool silent = (in->u32BufferFlags == BUFFER_SILENT);
        if (frames > m_maxFrames || m_floatInput.size() < static_cast<size_t>(frames) * ch ||
            m_floatOutput.size() < static_cast<size_t>(frames) * ch) {
            ++m_invalidCalls; ++m_processRejectFrameCapacity;
            m_lastProcessReject.store(5, std::memory_order_relaxed);
            out->u32ValidFrameCount = 0;
            out->u32BufferFlags = BUFFER_INVALID;
            return;
        }
        m_processFrames += frames;
        if (silent) ++m_silentCalls;
        if (m_resetProcessRequested.exchange(false, std::memory_order_acq_rel)) {
            m_blender.Reset();
            m_wetGain.store(0.0f, std::memory_order_release);
            m_wetAvailable.store(false, std::memory_order_release);
            m_recvRing.skip(m_recvRing.available());
        }

        float* inb = m_floatInput.data();
        float* outb = m_floatOutput.data();
        if (silent) {
            std::fill(inb, inb + static_cast<size_t>(frames) * ch, 0.0f);
        } else if (!mb_audio::Decode(reinterpret_cast<const void*>(in->pBuffer),
                                     inb, frames, m_audioFormat)) {
            ++m_invalidCalls; ++m_processRejectDecode;
            m_lastProcessReject.store(6, std::memory_order_relaxed);
            out->u32ValidFrameCount = 0;
            out->u32BufferFlags = BUFFER_INVALID;
            return;
        }
        m_lastInputTick.store(GetTickCount64(), std::memory_order_release);

        out->u32ValidFrameCount = frames;
        out->u32BufferFlags = in->u32BufferFlags;
        const bool bridgeReady = m_active.load(std::memory_order_relaxed) &&
            m_userEnabled.load(std::memory_order_relaxed) &&
            m_endpointEnabled.load(std::memory_order_relaxed) && frames != 0;

        // Only enabled endpoints publish microphone frames to ReaStream.
        // Blender still runs on every valid callback so a disabled endpoint can
        // discard stale wet frames and ramp smoothly back to the original input.
        if (bridgeReady) {
            float* sendMono = m_scratch.data();
            if (silent) {
                memset(sendMono, 0, frames * sizeof(float));
            } else if (ch == 1) {
                memcpy(sendMono, inb, frames * sizeof(float));
            } else {
                for (UINT32 i = 0; i < frames; ++i) {
                    float sum = 0.0f;
                    for (uint32_t channel = 0; channel < ch; ++channel) sum += inb[i * ch + channel];
                    sendMono[i] = sum / static_cast<float>(ch);
                }
            }
            const uint64_t sendDropped = m_sendRing.push(sendMono, frames);
            if (sendDropped) m_sendRingDrops.fetch_add(sendDropped, std::memory_order_relaxed);
            // The send worker polls its bounded ring; do not signal a kernel event
            // from this real-time callback.
        }

        // Preserve the dry input, then always let Blender apply the wet/dry ramp.
        // inb is safe scratch here: decoding is complete and output uses outb.
        if (silent) {
            memset(outb, 0, static_cast<size_t>(frames) * ch * sizeof(float));
        } else {
            memcpy(outb, inb, static_cast<size_t>(frames) * ch * sizeof(float));
        }
        m_blender.Process(outb, frames, ch, m_recvRing, bridgeReady, inb);
        const bool wetAvailable = m_blender.wetOk();
        const float wetGain = m_blender.wetGain();
        m_wetAvailable.store(wetAvailable, std::memory_order_release);
        m_wetGain.store(wetGain, std::memory_order_release);
        if (wetAvailable) m_wetProcessCalls.fetch_add(1, std::memory_order_relaxed);
        if (silent && !m_blender.touchedWet()) {
            out->u32BufferFlags = BUFFER_SILENT;
            return;
        }
        if (!mb_audio::Encode(outb, reinterpret_cast<void*>(out->pBuffer), frames, m_audioFormat)) {
            ++m_invalidCalls; ++m_processRejectEncode;
            m_lastProcessReject.store(7, std::memory_order_relaxed);
            out->u32ValidFrameCount = 0;
            out->u32BufferFlags = BUFFER_INVALID;
            return;
        }
        out->u32BufferFlags = BUFFER_VALID;
    }


private:
    // CBaseAudioProcessingObject defaults to Float32. MicBridge intentionally
    // accepts native PCM16/PCM24/PCM32 as well as IEEE Float32, so override
    // only its format policy while retaining the base lifecycle validation.
    HRESULT ValidateDefaultAPOFormat(UNCOMPRESSEDAUDIOFORMAT& audioFormat,
                                     bool isInput) override {
        static const GUID kPcmFormat =
            {0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
        static const GUID kFloatFormat =
            {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

        wchar_t formatGuid[40] = {};
        StringFromGUID2(audioFormat.guidFormatType, formatGuid, ARRAYSIZE(formatGuid));
        Log("APO instance=%ld CBase format policy input=%d guid=%ls channels=%lu bytes=%lu valid=%lu rate=%.3f mask=0x%08lX",
            m_instanceId, isInput, formatGuid, audioFormat.dwSamplesPerFrame,
            audioFormat.dwBytesPerSampleContainer, audioFormat.dwValidBitsPerSample,
            audioFormat.fFramesPerSecond, audioFormat.dwChannelMask);
        if (audioFormat.dwSamplesPerFrame == 0 || audioFormat.dwSamplesPerFrame > 8 ||
            !(audioFormat.fFramesPerSecond >= static_cast<FLOAT32>(mb::kMinRate) &&
              audioFormat.fFramesPerSecond <= static_cast<FLOAT32>(mb::kMaxRate))) {
            Log("APO instance=%ld CBase format policy REJECT reason=channels-or-rate input=%d channels=%lu rate=%.3f minRate=%u maxRate=%u",
                m_instanceId, isInput, audioFormat.dwSamplesPerFrame, audioFormat.fFramesPerSecond,
                mb::kMinRate, mb::kMaxRate);
            return APOERR_FORMAT_NOT_SUPPORTED;
        }

        if (IsEqualGUID(audioFormat.guidFormatType, kPcmFormat)) {
            const DWORD bytes = audioFormat.dwBytesPerSampleContainer;
            const DWORD bits = audioFormat.dwValidBitsPerSample;            const bool supportedPcm =
                (bytes == 2 && bits == 16) ||
                (bytes == 3 && bits == 24) ||
                (bytes == 4 && (bits == 24 || bits == 32));
            if (!supportedPcm) {
                Log("APO instance=%ld CBase format policy REJECT reason=unsupported-PCM-container input=%d bytes=%lu validBits=%lu",
                    m_instanceId, isInput, bytes, bits);
                return APOERR_FORMAT_NOT_SUPPORTED;
            }
        } else if (IsEqualGUID(audioFormat.guidFormatType, kFloatFormat)) {
            if (audioFormat.dwBytesPerSampleContainer != 4 ||
                audioFormat.dwValidBitsPerSample != 32) {
                Log("APO instance=%ld CBase format policy REJECT reason=unsupported-Float32-layout input=%d bytes=%lu validBits=%lu",
                    m_instanceId, isInput, audioFormat.dwBytesPerSampleContainer, audioFormat.dwValidBitsPerSample);
                return APOERR_FORMAT_NOT_SUPPORTED;
            }
        } else {
            Log("APO instance=%ld CBase format policy REJECT reason=unsupported-format-GUID input=%d guid=%ls",
                m_instanceId, isInput, formatGuid);
            return APOERR_FORMAT_NOT_SUPPORTED;
        }

        if (audioFormat.dwChannelMask != 0) {
            DWORD mask = audioFormat.dwChannelMask;
            UINT32 channelsInMask = 0;
            while (mask) {
                channelsInMask += (mask & 1u);
                mask >>= 1;
            }
            if (channelsInMask != audioFormat.dwSamplesPerFrame) {
                Log("APO instance=%ld CBase format policy REJECT reason=channel-mask-population input=%d mask=0x%08lX maskChannels=%u channels=%lu",
                    m_instanceId, isInput, audioFormat.dwChannelMask, channelsInMask, audioFormat.dwSamplesPerFrame);
                return APOERR_FORMAT_NOT_SUPPORTED;
            }
        }
        Log("APO instance=%ld CBase format policy ACCEPT input=%d guid=%ls channels=%lu bytes=%lu validBits=%lu rate=%.3f mask=0x%08lX",
            m_instanceId, isInput, formatGuid, audioFormat.dwSamplesPerFrame,
            audioFormat.dwBytesPerSampleContainer, audioFormat.dwValidBitsPerSample,
            audioFormat.fFramesPerSecond, audioFormat.dwChannelMask);
        return S_OK;
    }

    // ------------------------------------------------------------ تشغيل/إيقاف الجسر
    void StartBridge() {
        m_bridgeStartCode.store(0, std::memory_order_release); // 0=starting/not yet classified
        StopBridge();
        LoadConfig(m_cfg);
        wchar_t controlPath[MAX_PATH] = {};
        DataPath(controlPath, MAX_PATH, L"control.ini");
        m_userEnabled.store(GetPrivateProfileIntW(L"Control", L"Enabled", 1, controlPath) != 0,
                            std::memory_order_release);
        m_endpointEnabled.store(ReadEndpointProcessingEnabled(m_hasEndpointId ? m_endpointId : nullptr),
                                 std::memory_order_release);
        m_lastRxTick.store(0, std::memory_order_release);
        if (!m_cfg.enabled) {
            m_bridgeStartCode.store(1, std::memory_order_release); // disabled by INI
            m_latencyHns.store(0, std::memory_order_release);
            Log("Disabled in INI: pass-through");
            WriteStatus();
            return;
        }
        if (m_cfg.port < 1 || m_cfg.port > 65535 || !m_cfg.sendId[0] || !m_cfg.recvId[0] ||
            strcmp(m_cfg.sendId, m_cfg.recvId) == 0) {
            m_bridgeStartCode.store(2, std::memory_order_release); // invalid bridge configuration
            Log("Invalid bridge configuration: port=%d sendId='%s' receiveId='%s'",
                m_cfg.port, m_cfg.sendId, m_cfg.recvId);
            WriteStatus();
            return;
        }
        WSADATA wsa;
        int wsaRc = WSAStartup(MAKEWORD(2, 2), &wsa);
        if (wsaRc != 0) {
            m_bridgeStartCode.store(3, std::memory_order_release); // Winsock initialization failed
            Log("WSAStartup failed: rc=%d", wsaRc);
            WriteStatus();
            return;
        }
        m_wsa = true;
        const uint64_t requestedJitter = std::max<uint64_t>((uint64_t)m_rate * m_cfg.jitterMs / 1000, 2ull * m_maxFrames);
        // Keep the target and high-water mark within the fixed SPSC ring capacity.
        m_jitter = std::min<uint64_t>(requestedJitter, m_recvRing.capacity() / 2);
        m_hi = std::min<uint64_t>(m_jitter + m_rate / 10, m_recvRing.capacity() - 1);
        try {
            // Allocate all processing scratch on the LockForProcess control path.
            // APOProcess must never allocate, and allocation failure must not
            // escape a COM callback or leave Winsock initialized.
            m_scratch.assign(16384, 0.f);
            // A 4096-byte stereo/mono payload contains at most 1024 mono frames.
            // The largest supported rate ratio is 384 kHz / 8 kHz = 48:1.
            m_rs.assign(65536, 0.f);
        } catch (...) {
            m_bridgeStartCode.store(4, std::memory_order_release); // scratch allocation failed
            Log("Bridge startup failed: scratch allocation threw; keeping pass-through");
            m_scratch.clear();
            m_rs.clear();
            WSACleanup();
            m_wsa = false;
            m_latencyHns.store(0, std::memory_order_release);
            WriteStatus();
            return;
        }
        m_resampler.Reset();
        m_resamplerInputRate = 0;
        m_sendRing.reset();
        m_recvRing.reset();
        m_blender.Configure(m_rate, m_jitter, m_hi, m_cfg.fallback,
                            std::max<uint32_t>(1, m_rate / 200));
        m_pktRx = 0;
        m_pktTx = 0;
        m_sendRingDrops = 0;
        m_recvRingDrops = 0;
        m_underruns = 0;
        m_wetProcessCalls.store(0, std::memory_order_relaxed);
        // WriteStatus reads this baseline under the same mutex. Reset it under
        // that lock too, avoiding a race with the receive worker during restart.
        {
            std::lock_guard<std::mutex> statusGuard(m_statusMutex);
            m_lastStatusWetProcessCalls = 0;
        }
        m_stop = false;
        m_sendStartup.store(0, std::memory_order_release);
        m_recvStartup.store(0, std::memory_order_release);
        m_sendEvt = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        m_thSend = CreateThread(nullptr, 0, SendThunk, this, 0, nullptr);
        m_thRecv = CreateThread(nullptr, 0, RecvThunk, this, 0, nullptr);
        if (!m_sendEvt || !m_thSend || !m_thRecv) {
            m_bridgeStartCode.store(5, std::memory_order_release); // event or worker thread creation failed
            Log("Bridge startup failed: event=%d sendThread=%d recvThread=%d winerr=%lu", 
                m_sendEvt != nullptr, m_thSend != nullptr, m_thRecv != nullptr, GetLastError());
            StopBridge();
            WriteStatus();
            return;
        }
        if (!SetThreadPriority(m_thSend, THREAD_PRIORITY_HIGHEST))
            Log("WARNING: SetThreadPriority(send) failed: %lu", GetLastError());
        if (!SetThreadPriority(m_thRecv, THREAD_PRIORITY_HIGHEST))
            Log("WARNING: SetThreadPriority(recv) failed: %lu", GetLastError());

        // Do not advertise an active bridge until both worker sockets are ready.
        // LockForProcess is a control-path callback, so a bounded startup wait is safe here.
        const ULONGLONG deadline = GetTickCount64() + 1500;
        while (GetTickCount64() < deadline &&
               m_sendStartup.load(std::memory_order_acquire) == 0 &&
               m_recvStartup.load(std::memory_order_acquire) == 0) Sleep(5);
        while (GetTickCount64() < deadline &&
               (m_sendStartup.load(std::memory_order_acquire) == 0 ||
                m_recvStartup.load(std::memory_order_acquire) == 0)) Sleep(5);
        const int sendState = m_sendStartup.load(std::memory_order_acquire);
        const int recvState = m_recvStartup.load(std::memory_order_acquire);
        if (sendState != 1 || recvState != 1) {
            m_bridgeStartCode.store(6, std::memory_order_release); // worker socket startup failed or timed out
            Log("Bridge startup degraded: sendState=%d recvState=%d; keeping safe pass-through", sendState, recvState);
            StopBridge();
            WriteStatus();
            return;
        }
        m_latencyHns.store((HNSTIME)((m_jitter * 10000000ull) / m_rate), std::memory_order_release);
        m_active = true;
        m_bridgeStartCode.store(7, std::memory_order_release); // both workers ready; bridge active
        WriteStatus();
        Log("Started: rate=%u ch=%u maxFrames=%u send='%s' recv='%s' port=%d jitter=%llu samples latencyHns=%lld",
            m_rate, m_ch, m_maxFrames, m_cfg.sendId, m_cfg.recvId, m_cfg.port, (unsigned long long)m_jitter,
            (long long)m_latencyHns.load(std::memory_order_relaxed));
    }

    void StopBridge() {
        if (!m_thSend && !m_thRecv && !m_wsa) return;
        m_active = false;
        m_latencyHns.store(0, std::memory_order_release);
        m_stop = true;
        if (m_sendEvt) SetEvent(m_sendEvt);
        if (m_thSend) {
            DWORD wait = WaitForSingleObject(m_thSend, 5000);
            if (wait != WAIT_OBJECT_0) {
                Log("WARNING: send thread still active after 5s: wait=%lu error=%lu; waiting for safe shutdown", wait, GetLastError());
                WaitForSingleObject(m_thSend, INFINITE);
            }
            CloseHandle(m_thSend); m_thSend = nullptr;
        }
        if (m_thRecv) {
            DWORD wait = WaitForSingleObject(m_thRecv, 5000);
            if (wait != WAIT_OBJECT_0) {
                Log("WARNING: receive thread still active after 5s: wait=%lu error=%lu; waiting for safe shutdown", wait, GetLastError());
                WaitForSingleObject(m_thRecv, INFINITE);
            }
            CloseHandle(m_thRecv); m_thRecv = nullptr;
        }
        if (m_sendEvt) { CloseHandle(m_sendEvt); m_sendEvt = nullptr; }
        if (m_wsa) { WSACleanup(); m_wsa = false; }
        Log("Stopped: tx=%u rx=%u sendRingDrops=%llu recvRingDrops=%llu underruns=%u overruns=%u resampleCapacityHits=%u sendErrors=%u malformed=%u idMismatch=%u nonLocal=%u", m_pktTx.load(), m_pktRx.load(), (unsigned long long)m_sendRingDrops.load(), (unsigned long long)m_recvRingDrops.load(), m_blender.underruns(), m_blender.overruns(), m_resampleCapacityHits.load(), m_sendErrors.load(), m_badPackets.load(), m_idMismatches.load(), m_nonLocalPackets.load());
    }

    static DWORD WINAPI SendThunk(LPVOID p) { static_cast<MicBridgeAPO*>(p)->SendLoop(); return 0; }
    static DWORD WINAPI RecvThunk(LPVOID p) { static_cast<MicBridgeAPO*>(p)->RecvLoop(); return 0; }

    // ------------------------------------------------------------ خيط الإرسال
    void SendLoop() {
        SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (s == INVALID_SOCKET) { m_sendStartup.store(-1, std::memory_order_release); Log("send: socket failed %d", WSAGetLastError()); return; }
        Log("send: UDP socket created");
        BOOL on = TRUE;
        if (setsockopt(s, SOL_SOCKET, SO_BROADCAST, (const char*)&on, sizeof on) != 0) {
            const int error = WSAGetLastError(); m_sendStartup.store(-1, std::memory_order_release);
            Log("send: SO_BROADCAST failed %d", error); closesocket(s); return;
        }
        sockaddr_in dst{};
        dst.sin_family = AF_INET;
        dst.sin_port = htons((u_short)m_cfg.port);
        if (inet_pton(AF_INET, m_cfg.bcast, &dst.sin_addr) != 1) {
            m_sendStartup.store(-1, std::memory_order_release);
            Log("send: bad BroadcastAddress '%s'", m_cfg.bcast);
            closesocket(s);
            return;
        }
        m_sendStartup.store(1, std::memory_order_release);
        uint8_t pkt[sizeof(ReaHdr) + 1200];
        ReaHdr* h = reinterpret_cast<ReaHdr*>(pkt);
        float samples[300];
        ULONGLONG nextStatusWrite = 0;
        while (!m_stop) {
            const ULONGLONG now = GetTickCount64();
            if (now >= nextStatusWrite) {
                WriteStatus();
                nextStatusWrite = now + 500;
            }
            // Bounded polling avoids a SetEvent call from APOProcess.
            WaitForSingleObject(m_sendEvt, 5);
            for (;;) {
                // Bypass drops queued microphone frames before any further network send.
                if (!m_userEnabled.load(std::memory_order_acquire) ||
                    !m_endpointEnabled.load(std::memory_order_acquire)) {
                    const uint64_t pending = m_sendRing.available();
                    if (pending) m_sendRing.skip(pending);
                    break;
                }
                uint64_t n = m_sendRing.available();
                if (n == 0 || m_stop) break;
                if (n > 300) n = 300;
                m_sendRing.pop(samples, n);
                // A bypass that races with pop must not send the chunk already removed.
                if (!m_userEnabled.load(std::memory_order_acquire) ||
                    !m_endpointEnabled.load(std::memory_order_acquire)) continue;
                memset(h, 0, sizeof *h);
                memcpy(h->magic, "MRSR", 4);
                strncpy_s(h->id, sizeof h->id, m_cfg.sendId, _TRUNCATE);
                h->ch = 1;
                h->sr = m_rate;
                h->bytes = (uint16_t)(n * sizeof(float));
                h->size = (uint32_t)(sizeof(ReaHdr) + h->bytes);
                memcpy(pkt + sizeof(ReaHdr), samples, h->bytes);
                int sent = sendto(s, (const char*)pkt, (int)h->size, 0, (sockaddr*)&dst, sizeof dst);
                if (sent == (int)h->size) ++m_pktTx;
                else { ++m_sendErrors; Log("send: sendto failed/short: sent=%d expected=%u error=%d", sent, h->size, sent == SOCKET_ERROR ? WSAGetLastError() : 0); }
            }
        }
        closesocket(s);
    }

    // ------------------------------------------------------------ خيط الاستقبال
    void RecvLoop() {
        SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (s == INVALID_SOCKET) { m_recvStartup.store(-1, std::memory_order_release); Log("recv: socket failed %d", WSAGetLastError()); return; }
        Log("recv: UDP socket created");
        // ReaStream's fixed UDP/58710 listener and MicBridge must both receive
        // the same local-broadcast datagrams. Windows requires SO_REUSEADDR
        // for the second bind; unicast fan-out is not guaranteed, so use broadcast.
        BOOL reuse = TRUE;
        if (setsockopt(s, SOL_SOCKET, SO_REUSEADDR, (const char*)&reuse, sizeof reuse) != 0) {
            const int error = WSAGetLastError();
            m_recvStartup.store(-1, std::memory_order_release);
            Log("recv: SO_REUSEADDR failed %d", error); closesocket(s); return;
        }
        int rb = 1 << 20;
        if (setsockopt(s, SOL_SOCKET, SO_RCVBUF, (const char*)&rb, sizeof rb) != 0)
            Log("recv: SO_RCVBUF tuning failed %d (continuing with system default)", WSAGetLastError());
        DWORD to = 100;
        if (setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char*)&to, sizeof to) != 0) {
            const int error = WSAGetLastError();
            m_recvStartup.store(-1, std::memory_order_release);
            Log("recv: SO_RCVTIMEO failed %d", error); closesocket(s); return;
        }
        sockaddr_in a{};
        a.sin_family = AF_INET;
        a.sin_port = htons((u_short)m_cfg.port);
        if (inet_pton(AF_INET, m_cfg.bind, &a.sin_addr) != 1) {
            m_recvStartup.store(-1, std::memory_order_release);
            Log("recv: invalid BindAddress '%s'", m_cfg.bind);
            closesocket(s);
            return;
        }
        if (bind(s, (sockaddr*)&a, sizeof a) != 0) {
            const int error = WSAGetLastError();
            m_recvStartup.store(-1, std::memory_order_release);
            Log("recv: bind %s:%d failed, error %d (المايك سيمرّ بدون معالجة)", m_cfg.bind, m_cfg.port,
                error);
            closesocket(s);
            return;
        }
        Log("recv: listening on %s:%d", m_cfg.bind, m_cfg.port);
        m_recvStartup.store(1, std::memory_order_release);
        uint8_t pkt[mb::kHeaderSize + mb::kMaxRxBytes];
        float in[mb::kMaxRxBytes / sizeof(float)];
        uint8_t expectedId[32];
        mb::MakeId(m_cfg.recvId, expectedId);
        std::vector<DWORD> localAddresses;
        const ULONG addressStatus = EnumerateLocalIPv4(localAddresses);
        if (addressStatus != NO_ERROR)
            Log("recv: GetAdaptersAddresses failed %lu; only loopback will be accepted", addressStatus);
        else
            Log("recv: enumerated %u local IPv4 addresses", (unsigned)localAddresses.size());
        ULONGLONG nextControlPoll = 0;
        while (!m_stop) {
            const ULONGLONG now = GetTickCount64();
            if (now >= nextControlPoll) {
                wchar_t controlPath[MAX_PATH] = {};
                DataPath(controlPath, MAX_PATH, L"control.ini");
                const bool requestedEnabled = GetPrivateProfileIntW(L"Control", L"Enabled", 1, controlPath) != 0;
                const bool previousEnabled = m_userEnabled.exchange(requestedEnabled, std::memory_order_acq_rel);
                const bool requestedEndpointEnabled = ReadEndpointProcessingEnabled(
                    m_hasEndpointId ? m_endpointId : nullptr);
                const bool previousEndpointEnabled = m_endpointEnabled.exchange(
                    requestedEndpointEnabled, std::memory_order_acq_rel);
                if (previousEnabled != requestedEnabled ||
                    previousEndpointEnabled != requestedEndpointEnabled) {
                    // Refresh resampling continuity without resetting Blender's
                    // wet gain; the next APOProcess callback performs the crossfade.
                    m_resetRecvRequested.store(true, std::memory_order_release);
                    Log("UI processing control changed: globalEnabled=%d endpointEnabled=%d",
                        requestedEnabled, requestedEndpointEnabled);
                }
                nextControlPoll = now + 250;
            }
            if (m_resetRecvRequested.exchange(false, std::memory_order_acq_rel)) {
                m_resampler.Reset();
                m_resamplerInputRate = 0;
            }
            sockaddr_in sender{};
            int senderLen = sizeof(sender);
            int n = recvfrom(s, (char*)pkt, sizeof pkt, 0,
                             (sockaddr*)&sender, &senderLen);
            if (n <= 0) {
                if (WSAGetLastError() != WSAETIMEDOUT && !m_stop) Sleep(10);
                continue;
            }
            // ReaStream's *local broadcast can originate from any local NIC address.
            // Accept local interface addresses (including loopback), reject remote hosts.
            if (!IsLocalIPv4(sender.sin_addr.s_addr, localAddresses)) {
                ++m_nonLocalPackets;
                continue;
            }
            if (n < (int)mb::kHeaderSize) { ++m_badPackets; continue; }
            mb::Parsed parsed{};
            const mb::Parse parse = mb::ParseAudio(pkt, (size_t)n, expectedId, parsed);
            if (parse == mb::Parse::BadId) { ++m_idMismatches; continue; }
            if (parse != mb::Parse::Ok || parsed.sizeFieldMismatch ||
                (parsed.ch != 1 && parsed.ch != 2)) {
                ++m_badPackets;
                continue;
            }
            const uint32_t chs = parsed.ch, sr = parsed.sr, frames = parsed.frames;
            // The capture endpoint is mono; average mono/stereo ReaStream payloads.
            // ParseAudio validates the 47-byte header, payload bounds and float alignment.
            if (frames == 0) continue;

            // ReaStream Float32 payload is planar: [all channel 0][all channel 1].
            // ExtractMono averages the channels into the mono bridge stream.
            mb::ExtractMono(parsed.data, frames, chs, -1, in);
            ++m_pktRx;
            m_lastRxTick.store(GetTickCount64(), std::memory_order_release);
            if (!m_userEnabled.load(std::memory_order_acquire) ||
                !m_endpointEnabled.load(std::memory_order_acquire)) continue;

            if (sr == m_rate) {
                m_resampler.Reset();
                m_resamplerInputRate = 0;
                const uint64_t dropped = m_recvRing.push(in, frames);
                if (dropped) m_recvRingDrops.fetch_add(dropped, std::memory_order_relaxed);
            } else {
                if (m_resamplerInputRate != sr) {
                    m_resampler.Reset();
                    m_resamplerInputRate = sr;
                }
                const double step = (double)sr / (double)m_rate;
                const size_t outN = m_resampler.Process(in, frames, step, m_rs.data(), m_rs.size());
                if (outN == m_rs.size()) ++m_resampleCapacityHits;
                const uint64_t dropped = m_recvRing.push(m_rs.data(), outN);
                if (dropped) m_recvRingDrops.fetch_add(dropped, std::memory_order_relaxed);
            }
        }
        closesocket(s);
    }


    void LogStatusFailureOnce(uint32_t bit, const char* reason, DWORD win32Error, HRESULT result) {
        const uint32_t mask = 1u << bit;
        const uint32_t previous = m_statusFailureMask.fetch_or(mask, std::memory_order_relaxed);
        if ((previous & mask) == 0) {
            Log("WriteStatus failed: %s | win32=%lu hr=0x%08lX",
                reason, win32Error, static_cast<unsigned long>(result));
        }
    }

    void WriteStatus() {
        // Each endpoint owns a distinct SHA-256 status file. Never publish an
        // unidentified APO instance into a shared status slot.
        std::lock_guard<std::mutex> statusGuard(m_statusMutex);
        if (!m_hasEndpointId || !m_endpointId[0]) {
            LogStatusFailureOnce(0, "endpoint identity unavailable; per-endpoint status was not published",
                                 ERROR_NOT_FOUND, S_OK);
            return;
        }

        char endpointIdUtf8[1536] = {};
        const int converted = WideCharToMultiByte(CP_UTF8, 0, m_endpointId, -1,
            endpointIdUtf8, (int)sizeof(endpointIdUtf8), nullptr, nullptr);
        if (converted <= 1) {
            const DWORD error = GetLastError();
            LogStatusFailureOnce(1, "WideCharToMultiByte(endpoint ID)",
                                 converted == 0 ? error : ERROR_INVALID_DATA, S_OK);
            return;
        }

        HCRYPTPROV provider = 0;
        HCRYPTHASH endpointHash = 0;
        BYTE digest[32] = {};
        DWORD digestBytes = sizeof(digest);
        if (!CryptAcquireContextW(&provider, nullptr, nullptr, PROV_RSA_AES, CRYPT_VERIFYCONTEXT)) {
            const DWORD error = GetLastError();
            LogStatusFailureOnce(2, "CryptAcquireContextW(SHA-256)", error, S_OK);
            return;
        }
        if (!CryptCreateHash(provider, CALG_SHA_256, 0, 0, &endpointHash)) {
            const DWORD error = GetLastError();
            CryptReleaseContext(provider, 0);
            LogStatusFailureOnce(3, "CryptCreateHash(SHA-256)", error, S_OK);
            return;
        }
        if (!CryptHashData(endpointHash,
            reinterpret_cast<const BYTE*>(endpointIdUtf8), (DWORD)(converted - 1), 0)) {
            const DWORD error = GetLastError();
            CryptDestroyHash(endpointHash);
            CryptReleaseContext(provider, 0);
            LogStatusFailureOnce(4, "CryptHashData(endpoint ID)", error, S_OK);
            return;
        }
        if (!CryptGetHashParam(endpointHash, HP_HASHVAL, digest, &digestBytes, 0)) {
            const DWORD error = GetLastError();
            CryptDestroyHash(endpointHash);
            CryptReleaseContext(provider, 0);
            LogStatusFailureOnce(5, "CryptGetHashParam(SHA-256)", error, S_OK);
            return;
        }
        CryptDestroyHash(endpointHash);
        CryptReleaseContext(provider, 0);
        if (digestBytes != sizeof(digest)) {
            LogStatusFailureOnce(6, "SHA-256 digest length validation", ERROR_INVALID_DATA, S_OK);
            return;
        }

        static const wchar_t hex[] = L"0123456789abcdef";
        wchar_t hashName[65] = {};
        for (size_t i = 0; i < sizeof(digest); ++i) {
            hashName[i * 2] = hex[digest[i] >> 4];
            hashName[i * 2 + 1] = hex[digest[i] & 0x0f];
        }

        wchar_t statusDir[MAX_PATH] = {}, statusPath[MAX_PATH] = {}, tempPath[MAX_PATH] = {};
        DataPath(statusDir, MAX_PATH, L"status");
        if (!CreateDirectoryW(statusDir, nullptr)) {
            const DWORD error = GetLastError();
            if (error != ERROR_ALREADY_EXISTS) {
                LogStatusFailureOnce(7, "CreateDirectoryW(status)", error, S_OK);
                return;
            }
        }
        const DWORD statusDirAttributes = GetFileAttributesW(statusDir);
        if (statusDirAttributes == INVALID_FILE_ATTRIBUTES) {
            const DWORD error = GetLastError();
            LogStatusFailureOnce(8, "GetFileAttributesW(status directory)", error, S_OK);
            return;
        }
        if ((statusDirAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
            LogStatusFailureOnce(8, "status path exists but is not a directory", ERROR_DIRECTORY, S_OK);
            return;
        }
        HRESULT pathHr = StringCchPrintfW(statusPath, ARRAYSIZE(statusPath),
            L"%s\\%s.status", statusDir, hashName);
        if (FAILED(pathHr)) {
            LogStatusFailureOnce(9, "status path formatting", 0, pathHr);
            return;
        }
        pathHr = StringCchPrintfW(tempPath, ARRAYSIZE(tempPath),
            L"%s.%lu.%lu.tmp", statusPath, GetCurrentProcessId(), GetCurrentThreadId());
        if (FAILED(pathHr)) {
            LogStatusFailureOnce(10, "temporary status path formatting", 0, pathHr);
            return;
        }

        const bool configured = m_cfg.enabled;
        const bool userEnabled = m_userEnabled.load(std::memory_order_acquire);
        const bool endpointEnabled = m_endpointEnabled.load(std::memory_order_acquire);
        const bool active = m_active.load(std::memory_order_acquire);
        const int bridgeStartCode = m_bridgeStartCode.load(std::memory_order_acquire);
        const ULONGLONG now = GetTickCount64();
        const ULONGLONG lastRx = m_lastRxTick.load(std::memory_order_acquire);
        const bool receiving = lastRx != 0 && now - lastRx < 1500;
        const uint64_t wetCalls = m_wetProcessCalls.load(std::memory_order_relaxed);
        const uint64_t processCalls = m_processCalls.load(std::memory_order_relaxed);
        const uint64_t processFrames = m_processFrames.load(std::memory_order_relaxed);
        const bool apoReady = m_apoReady.load(std::memory_order_acquire);
        const ULONGLONG lastInput = m_lastInputTick.load(std::memory_order_acquire);
        const bool inputReady = apoReady && lastInput != 0 && now - lastInput < 1500;
        const bool sendReady = active && m_sendStartup.load(std::memory_order_acquire) == 1;
        // Connection reflects APO/input/send readiness, independently of wet-processing enablement.
        const bool connected = configured && apoReady && inputReady && sendReady;
        const bool wetProcessing = wetCalls > m_lastStatusWetProcessCalls;
        m_lastStatusWetProcessCalls = wetCalls;
        const bool wetAvailable = m_wetAvailable.load(std::memory_order_acquire);
        const float wetGain = std::max(0.0f, std::min(1.0f, m_wetGain.load(std::memory_order_acquire)));
        const float dryGain = m_cfg.fallback ? (1.0f - wetGain) : 0.0f;
        const bool wetFull = wetAvailable && wetProcessing && wetGain >= 0.9999f;
        const ULONGLONG rxAgeMs = lastRx == 0 ? ULLONG_MAX : now - lastRx;
        const char* state = !configured ? "DISABLED" :
            ((!userEnabled || !endpointEnabled) ? "BYPASS" : (!active || !receiving || !inputReady || !wetAvailable
                ? (wetGain > 0.0f ? "RECOVERING" : "FALLBACK")
                : (wetFull ? "PROCESSING" : "RECOVERING")));
        FILETIME ft{};
        GetSystemTimeAsFileTime(&ft);
        ULARGE_INTEGER stamp{};
        stamp.LowPart = ft.dwLowDateTime;
        stamp.HighPart = ft.dwHighDateTime;
        char body[2048] = {};
        const int length = sprintf_s(body, sizeof(body),
            "ts=%llu\nstate=%s\nendpointId=%s\nglobalEnabled=%d\nendpointEnabled=%d\nbridgeStartCode=%d\nwet=%d\nwetAvailable=%d\nwetPercent=%.1f\ndryPercent=%.1f\nbufMs=%.2f\nblockMs=%.2f\nrate=%u\nch=%u\ntx=%u\nrx=%u\nunderruns=%u\nbind=%d\nprocessCalls=%llu\nprocessFrames=%llu\nrxAgeMs=%llu\nsendErrors=%u\ninvalidCalls=%llu\nprocessRejectCode=%u\nrejectConnection=%llu\nrejectBufferInvalid=%llu\nrejectBufferFlags=%llu\nrejectNullBuffer=%llu\nrejectFrameCapacity=%llu\nrejectDecode=%llu\nrejectEncode=%llu\nsendDrops=%llu\nreceiveDrops=%llu\napoReady=%d\ninputReady=%d\nsendReady=%d\nconnected=%d\n",
            (unsigned long long)stamp.QuadPart, state, endpointIdUtf8,
            userEnabled ? 1 : 0, endpointEnabled ? 1 : 0, bridgeStartCode, wetFull ? 1 : 0,
            wetAvailable ? 1 : 0, wetGain * 100.0f, dryGain * 100.0f,
            m_rate ? (double)m_jitter * 1000.0 / m_rate : 0.0,
            m_rate ? (double)m_maxFrames * 1000.0 / m_rate : 0.0,
            m_rate, m_ch, m_pktTx.load(std::memory_order_relaxed),
            m_pktRx.load(std::memory_order_relaxed), m_blender.underruns(),
            m_recvStartup.load(std::memory_order_acquire) == 1 ? 1 : 0,
            (unsigned long long)processCalls, (unsigned long long)processFrames,
            (unsigned long long)rxAgeMs, m_sendErrors.load(std::memory_order_relaxed),
            (unsigned long long)m_invalidCalls.load(std::memory_order_relaxed),
            m_lastProcessReject.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectConnection.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectBufferInvalid.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectBufferFlags.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectNullBuffer.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectFrameCapacity.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectDecode.load(std::memory_order_relaxed),
            (unsigned long long)m_processRejectEncode.load(std::memory_order_relaxed),
            (unsigned long long)m_sendRingDrops.load(std::memory_order_relaxed),
            (unsigned long long)m_recvRingDrops.load(std::memory_order_relaxed),
            apoReady ? 1 : 0, inputReady ? 1 : 0, sendReady ? 1 : 0, connected ? 1 : 0);
        if (length <= 0) {
            LogStatusFailureOnce(11, "status body formatting", 0, E_FAIL);
            return;
        }

        HANDLE file = CreateFileW(tempPath, GENERIC_WRITE, FILE_SHARE_READ, nullptr,
                                  CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
        if (file == INVALID_HANDLE_VALUE) {
            const DWORD error = GetLastError();
            LogStatusFailureOnce(12, "CreateFileW(status temp)", error, S_OK);
            return;
        }
        DWORD written = 0;
        const DWORD expected = (DWORD)length;
        const BOOL writeOk = WriteFile(file, body, expected, &written, nullptr);
        const DWORD writeError = writeOk ? (written == expected ? ERROR_SUCCESS : ERROR_WRITE_FAULT)
                                         : GetLastError();
        const BOOL flushOk = writeOk && written == expected ? FlushFileBuffers(file) : FALSE;
        const DWORD flushError = flushOk ? ERROR_SUCCESS :
            (writeOk && written == expected ? GetLastError() : ERROR_SUCCESS);
        CloseHandle(file);

        if (!writeOk || written != expected) {
            LogStatusFailureOnce(13, "WriteFile(status temp)", writeError, S_OK);
            DeleteFileW(tempPath);
            return;
        }
        if (!flushOk) {
            LogStatusFailureOnce(14, "FlushFileBuffers(status temp)", flushError, S_OK);
            DeleteFileW(tempPath);
            return;
        }

        if (!MoveFileExW(tempPath, statusPath, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            const DWORD error = GetLastError();
            LogStatusFailureOnce(15, "MoveFileExW(status temp)", error, S_OK);
            DeleteFileW(tempPath);
            return;
        }
        if (!m_statusPublishedLogged.exchange(true, std::memory_order_relaxed))
            Log("WriteStatus published endpoint status path=%ls", statusPath);
    }

    // ------------------------------------------------------------ الحالة
    std::mutex m_statusMutex;
    std::atomic<uint32_t> m_statusFailureMask{0};
    std::atomic<bool> m_statusPublishedLogged{false};
    const long m_instanceId = ++g_nextObjectId;
    std::atomic<long> m_ref{1};
    IUnknown* m_outer = nullptr;
    NonDelegatingUnknown m_nonDelegatingUnknown;
    bool m_initialized = false;
    bool m_locked = false;
    bool m_hasSystemEffectsContext = false;
    bool m_hasEndpointId = false;
    bool m_discoveryOnly = false;
    bool m_bridgeActivationAllowed = false;
    wchar_t m_endpointId[512] = {};
    GUID m_audioProcessingMode{};
    Config m_cfg{};
    uint32_t m_rate = 48000, m_ch = 1, m_maxFrames = 0;
    std::atomic<bool> m_active{false}, m_stop{false}, m_userEnabled{true},
        m_endpointEnabled{true}, m_apoReady{false};
    // 0=starting/unclassified, 1=disabled, 2=bad config, 3=WSA failure,
    // 4=allocation failure, 5=event/thread failure, 6=worker startup failure, 7=active.
    std::atomic<int> m_bridgeStartCode{0};
    std::atomic<ULONGLONG> m_lastRxTick{0}, m_lastInputTick{0};
    std::atomic<HNSTIME> m_latencyHns{0};
    std::atomic<bool> m_resetProcessRequested{false}, m_resetRecvRequested{false};
    std::atomic<int> m_sendStartup{0}, m_recvStartup{0}; // 0=pending, 1=ready, -1=failed
    bool m_wsa = false;
    mb::SpscRing m_sendRing{1u << 16}, m_recvRing{1u << 16};
    mb::Blender m_blender;
    uint64_t m_jitter = 0, m_hi = 0;
    std::vector<float> m_scratch, m_rs;
    std::vector<float> m_floatInput, m_floatOutput;
    mb_audio::Format m_audioFormat{};
    mb::LinearResampler m_resampler;
    uint32_t m_resamplerInputRate = 0;
    std::atomic<uint32_t> m_resampleCapacityHits{0}, m_nonLocalPackets{0};
    std::atomic<uint64_t> m_sendRingDrops{0}, m_recvRingDrops{0};
    HANDLE m_sendEvt = nullptr, m_thSend = nullptr, m_thRecv = nullptr;
    std::atomic<uint32_t> m_pktRx{0}, m_pktTx{0}, m_underruns{0}, m_badPackets{0}, m_idMismatches{0}, m_sendErrors{0};
    std::atomic<uint64_t> m_wetProcessCalls{0};
    std::atomic<float> m_wetGain{0.0f};
    std::atomic<bool> m_wetAvailable{false};
    uint64_t m_lastStatusWetProcessCalls = 0;
    std::atomic<uint64_t> m_processCalls{0}, m_processFrames{0}, m_silentCalls{0}, m_invalidCalls{0};
    // Real-time callback diagnostics: counters only; file I/O stays on control/worker threads.
    // Last reject codes: 1=connection, 2=BUFFER_INVALID, 3=buffer flags, 4=null buffer,
    // 5=frame/scratch capacity, 6=decode failure, 7=encode failure.
    std::atomic<uint32_t> m_lastProcessReject{0};
    std::atomic<uint64_t> m_processRejectConnection{0}, m_processRejectBufferInvalid{0},
        m_processRejectBufferFlags{0}, m_processRejectNullBuffer{0}, m_processRejectFrameCapacity{0},
        m_processRejectDecode{0}, m_processRejectEncode{0};
};

// ---------------------------------------------------------------- Class factory
class Factory : public IClassFactory {
public:
    STDMETHOD(QueryInterface)(REFIID iid, void** ppv) override {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        HRESULT hr = E_NOINTERFACE;
        if (iid == __uuidof(IUnknown) || iid == __uuidof(IClassFactory)) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            hr = S_OK;
        }
        wchar_t iidText[40] = {};
        StringFromGUID2(iid, iidText, ARRAYSIZE(iidText));
        Log("Factory::QueryInterface iid=%ls hr=0x%08X", iidText, (unsigned)hr);
        return hr;
    }
    STDMETHOD_(ULONG, AddRef)() override {
        const long refs = ++m_ref;
        ++g_factoryRefs;
        return static_cast<ULONG>(refs);
    }
    STDMETHOD_(ULONG, Release)() override {
        const long refs = --m_ref;
        --g_factoryRefs;
        return static_cast<ULONG>(refs);
    }
    STDMETHOD(CreateInstance)(IUnknown* outer, REFIID iid, void** ppv) override {
        wchar_t iidText[40] = {};
        StringFromGUID2(iid, iidText, ARRAYSIZE(iidText));        PVOID stackFrames[8] = {};
        const USHORT frameCount = RtlCaptureStackBackTrace(
            1, ARRAYSIZE(stackFrames), stackFrames, nullptr);
        Log("ClassFactory::CreateInstance entry outer=%p aggregation=%d iid=%ls ppv=%p stackFrames=%u",
            outer, outer != nullptr, iidText, ppv, (unsigned)frameCount);
        for (USHORT i = 0; i < frameCount; ++i) {
            MEMORY_BASIC_INFORMATION mbi{};
            wchar_t modulePath[MAX_PATH] = L"<unmapped>";
            if (VirtualQuery(stackFrames[i], &mbi, sizeof(mbi)) == sizeof(mbi) && mbi.AllocationBase) {
                GetModuleFileNameW((HMODULE)mbi.AllocationBase, modulePath, ARRAYSIZE(modulePath));
            }
            Log("ClassFactory::CreateInstance caller-frame[%u]=%p module=%ls",
                (unsigned)i, stackFrames[i], modulePath);
        }
        if (!ppv) {
            Log("ClassFactory::CreateInstance rejected: null ppv");
            return E_POINTER;
        }
        *ppv = nullptr;
        if (outer && iid != __uuidof(IUnknown)) {
            Log("ClassFactory::CreateInstance rejected invalid aggregated IID=%ls", iidText);
            return CLASS_E_NOAGGREGATION;
        }
        Log("ClassFactory::CreateInstance requested iid=%ls aggregation=%d", iidText, outer != nullptr);
        MicBridgeAPO* o = new (std::nothrow) MicBridgeAPO(outer);
        if (!o) {
            Log("ClassFactory::CreateInstance allocation failed: E_OUTOFMEMORY");
            return E_OUTOFMEMORY;
        }
        HRESULT hr = o->NonDelegatingQueryInterface(iid, ppv);
        Log("ClassFactory::CreateInstance nondelegating QI hr=0x%08X", (unsigned)hr);
        o->NonDelegatingRelease();
        return hr;
    }
    STDMETHOD(LockServer)(BOOL lock) override {
        if (lock) {
            ++g_serverLocks;
        } else {
            long current = g_serverLocks.load();
            while (current > 0 && !g_serverLocks.compare_exchange_weak(current, current - 1)) {}
            if (current <= 0) {
                Log("Factory::LockServer(FALSE) ignored: no matching server lock");
                return E_UNEXPECTED;
            }
        }
        return S_OK;
    }

private:
    std::atomic<long> m_ref{0};
};

extern "C" HRESULT __stdcall DllGetClassObject(REFCLSID rclsid, REFIID riid, void** ppv) {
    wchar_t clsidText[40] = {}, iidText[40] = {};
    StringFromGUID2(rclsid, clsidText, ARRAYSIZE(clsidText));
    StringFromGUID2(riid, iidText, ARRAYSIZE(iidText));
    Log("DllGetClassObject entry clsid=%ls iid=%ls ppv=%p", clsidText, iidText, ppv);
    if (!ppv) {
        Log("DllGetClassObject rejected: null ppv");
        return E_POINTER;
    }
    *ppv = nullptr;
    if (!IsEqualCLSID(rclsid, CLSID_MicBridgeAPO)) {
        Log("DllGetClassObject rejected: class not available for clsid=%ls", clsidText);
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    Log("DllGetClassObject requested for MicBridgeAPO");
    static INIT_ONCE diagnosticOnce = INIT_ONCE_STATIC_INIT;
    InitOnceExecuteOnce(&diagnosticOnce,
        [](PINIT_ONCE, PVOID, PVOID*) -> BOOL { RunStartupDiagnostics(); return TRUE; },
        nullptr, nullptr);
    static Factory f;
    HRESULT hr = f.QueryInterface(riid, ppv);
    Log("DllGetClassObject hr=0x%08X", (unsigned)hr);
    return hr;
}

extern "C" HRESULT __stdcall DllCanUnloadNow() {
    const long objects = g_objects.load(std::memory_order_acquire);
    const long factoryRefs = g_factoryRefs.load(std::memory_order_acquire);
    const long serverLocks = g_serverLocks.load(std::memory_order_acquire);
    const HRESULT result = (objects == 0 && factoryRefs == 0 && serverLocks == 0) ? S_OK : S_FALSE;
    static std::atomic<int> lastReported{-1};
    const int state = result == S_OK ? 1 : 0;
    const int previous = lastReported.exchange(state, std::memory_order_acq_rel);
    if (previous != state) {
        Log("LIFETIME event=DLL_CAN_UNLOAD_NOW result=%s objects=%ld factoryRefs=%ld serverLocks=%ld reason=%s",
            result == S_OK ? "S_OK" : "S_FALSE", objects, factoryRefs, serverLocks,
            result == S_OK ? "all COM lifetime counters are zero" : "one or more COM references or server locks remain");
    }
    return result;
}

BOOL APIENTRY DllMain(HMODULE h, DWORD reason, LPVOID reserved) {
    // DllMain runs under the loader lock: never perform file I/O or call Log here.
    if (reason == DLL_PROCESS_ATTACH) {
        g_module = h;
        DisableThreadLibraryCalls(h);
        OutputDebugStringW(L"[MicBridge] DLL_PROCESS_ATTACH: MicBridgeAPO module loaded; detailed diagnostics will be written when COM entry points run.\n");
    } else if (reason == DLL_PROCESS_DETACH) {
        OutputDebugStringW(reserved
            ? L"[MicBridge] DLL_PROCESS_DETACH: process is terminating; Windows is unloading MicBridgeAPO.\n"
            : L"[MicBridge] DLL_PROCESS_DETACH: module is being unloaded while process remains alive.\n");
    }
    return TRUE;
}