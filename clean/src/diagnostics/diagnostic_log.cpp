#include "diagnostics/diagnostic_log.h"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <iterator>
#include <mutex>
#include <string>
#include <vector>

namespace micbridge::diagnostics {
namespace {
std::mutex g_log_mutex;
std::wstring g_log_path;
unsigned long long g_sequence = 0;
bool g_using_temp_fallback = false;
bool g_fallback_event_written = false;

std::wstring Clean(const std::wstring& value) {
    std::wstring result = value;
    for (auto& ch : result) {
        if (ch == L'\r' || ch == L'\n' || ch == L'\t') ch = L' ';
        else if (ch == L'"') ch = L'\'';
    }
    return result;
}

bool EnsureDirectory(const std::wstring& path) {
    if (path.empty()) return false;
    if (CreateDirectoryW(path.c_str(), nullptr)) return true;
    const DWORD error = GetLastError();
    if (error == ERROR_ALREADY_EXISTS) {
        const DWORD attributes = GetFileAttributesW(path.c_str());
        return attributes != INVALID_FILE_ATTRIBUTES &&
               (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    }
    return false;
}

bool SelectLogPath() {
    wchar_t program_data[32768] = {};
    const DWORD length = GetEnvironmentVariableW(
        L"ProgramData", program_data, static_cast<DWORD>(std::size(program_data)));
    if (length && length < std::size(program_data)) {
        const std::wstring root = std::wstring(program_data, length) + L"\\MicBridgeAPO";
        const std::wstring logs = root + L"\\Logs";
        if ((EnsureDirectory(root) || GetFileAttributesW(root.c_str()) != INVALID_FILE_ATTRIBUTES) &&
            (EnsureDirectory(logs) || GetFileAttributesW(logs.c_str()) != INVALID_FILE_ATTRIBUTES)) {
            g_log_path = logs + L"\\MicBridge-Backend.log";
            g_using_temp_fallback = false;
            return true;
        }
    }

    wchar_t temp[MAX_PATH] = {};
    const DWORD temp_length = GetTempPathW(MAX_PATH, temp);
    if (!temp_length || temp_length >= MAX_PATH) return false;
    const std::wstring fallback = std::wstring(temp) + L"MicBridgeAPO-MicBridge-Backend.log";
    g_log_path = fallback;
    g_using_temp_fallback = true;
    return true;
}

bool AppendLine(const std::string& utf8) {
    if (g_log_path.empty() && !SelectLogPath()) return false;

    HANDLE file = CreateFileW(g_log_path.c_str(), FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
        OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        if (g_log_path.find(L"MicBridgeAPO\\Logs") != std::wstring::npos) {
            wchar_t temp[MAX_PATH] = {};
            const DWORD length = GetTempPathW(MAX_PATH, temp);
            if (length && length < MAX_PATH) {
                g_log_path = std::wstring(temp) + L"MicBridgeAPO-MicBridge-Backend.log";
                g_using_temp_fallback = true;
                file = CreateFileW(g_log_path.c_str(), FILE_APPEND_DATA,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                    OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
            }
        }
    }
    if (file == INVALID_HANDLE_VALUE) return false;

    LARGE_INTEGER size{};
    if (GetFileSizeEx(file, &size) && size.QuadPart > (1ll << 20)) {
        CloseHandle(file);
        const std::wstring previous = g_log_path + L".1";
        DeleteFileW(previous.c_str());
        if (MoveFileExW(g_log_path.c_str(), previous.c_str(), MOVEFILE_REPLACE_EXISTING)) {
            file = CreateFileW(g_log_path.c_str(), FILE_APPEND_DATA,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        } else {
            file = CreateFileW(g_log_path.c_str(), FILE_APPEND_DATA,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        }
    }
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    const BOOL ok = WriteFile(file, utf8.data(), static_cast<DWORD>(utf8.size()),
                              &written, nullptr) && written == utf8.size();
    FlushFileBuffers(file);
    CloseHandle(file);
    return ok != FALSE;
}
} // namespace

void InitializeDiagnosticLog() noexcept {
    WriteDiagnosticLog(L"Logging", L"Initialize", L"READY", L"Backend diagnostic logging initialized.");
}

void WriteDiagnosticLog(const wchar_t* component,
                        const wchar_t* stage,
                        const wchar_t* outcome,
                        const std::wstring& detail) noexcept {
    try {
        std::lock_guard<std::mutex> guard(g_log_mutex);
        if (g_log_path.empty() && !SelectLogPath()) {
            OutputDebugStringW(L"[MicBridge] Unable to resolve backend diagnostic log path.\n");
            return;
        }
        SYSTEMTIME now{};
        GetLocalTime(&now);
        const std::wstring line =
            std::to_wstring(now.wYear) + L"-" +
            (now.wMonth < 10 ? L"0" : L"") + std::to_wstring(now.wMonth) + L"-" +
            (now.wDay < 10 ? L"0" : L"") + std::to_wstring(now.wDay) + L" " +
            (now.wHour < 10 ? L"0" : L"") + std::to_wstring(now.wHour) + L":" +
            (now.wMinute < 10 ? L"0" : L"") + std::to_wstring(now.wMinute) + L":" +
            (now.wSecond < 10 ? L"0" : L"") + std::to_wstring(now.wSecond) + L"." +
            (now.wMilliseconds < 100 ? (now.wMilliseconds < 10 ? L"00" : L"0") : L"") +
            std::to_wstring(now.wMilliseconds) + L" seq=" + std::to_wstring(++g_sequence) +
            L" [PID=" + std::to_wstring(GetCurrentProcessId()) +
            L" TID=" + std::to_wstring(GetCurrentThreadId()) +
            L"] component=\"" + Clean(component ? component : L"Unknown") +
            L"\" stage=\"" + Clean(stage ? stage : L"Unknown") +
            L"\" outcome=\"" + Clean(outcome ? outcome : L"INFO") +
            L"\" detail=\"" + Clean(detail) + L"\"\r\n";
        const int bytes = WideCharToMultiByte(CP_UTF8, 0, line.c_str(),
            static_cast<int>(line.size()), nullptr, 0, nullptr, nullptr);
        if (bytes <= 0) {
            OutputDebugStringW(line.c_str());
            return;
        }
        std::string utf8(static_cast<size_t>(bytes), '\0');
        WideCharToMultiByte(CP_UTF8, 0, line.c_str(),
            static_cast<int>(line.size()), utf8.data(), bytes, nullptr, nullptr);
        if (!AppendLine(utf8)) {
            OutputDebugStringW(line.c_str());
        } else if (g_using_temp_fallback && !g_fallback_event_written) {
            g_fallback_event_written = true;
            const std::wstring fallback_line = L"component=\\\"Logging\\\" stage=\\\"Logging.Failover\\\" outcome=\\\"FALLBACK\\\" detail=\\\"ProgramData backend log unavailable; switched to TEMP\\\"\\r\\n";
            const int fallback_bytes = WideCharToMultiByte(CP_UTF8, 0, fallback_line.c_str(), static_cast<int>(fallback_line.size()), nullptr, 0, nullptr, nullptr);
            if (fallback_bytes > 0) {
                std::string fallback_utf8(static_cast<size_t>(fallback_bytes), '\\0');
                WideCharToMultiByte(CP_UTF8, 0, fallback_line.c_str(), static_cast<int>(fallback_line.size()), fallback_utf8.data(), fallback_bytes, nullptr, nullptr);
                if (!AppendLine(fallback_utf8)) OutputDebugStringW(fallback_line.c_str());
            }
        }
    } catch (...) {
        OutputDebugStringW(L"[MicBridge] Exception while writing backend diagnostic log.\n");
    }
}

} // namespace micbridge::diagnostics
#endif
