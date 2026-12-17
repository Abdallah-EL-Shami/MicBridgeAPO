#include "platform/windows/endpoint_operation_journal.h"
#include <windows.h>
#include <objbase.h>
#include <vector>

namespace micbridge::platform::windows {
namespace {
bool Hex(wchar_t c) {
    return (c >= L'0' && c <= L'9') || (c >= L'a' && c <= L'f') ||
           (c >= L'A' && c <= L'F');
}
bool ValidEndpoint(const std::wstring& id) {
    if (id.size() != 55 || id.compare(0, 7, L"{0.0.1.") != 0 ||
        id[15] != L'}' || id[16] != L'.' || id[17] != L'{') return false;
    for (size_t i = 7; i < 15; ++i) if (!Hex(id[i])) return false;
    for (size_t i = 18; i < id.size(); ++i) {
        if (i == 26 || i == 31 || i == 36 || i == 41) {
            if (id[i] != L'-') return false;
        } else if (i == 54) {
            if (id[i] != L'}') return false;
        } else if (!Hex(id[i])) return false;
    }
    GUID guid{};
    return SUCCEEDED(CLSIDFromString(id.substr(17).c_str(), &guid));
}
bool ReadJournal(const std::wstring& path, std::wstring* id) {
    if (!id) return false;
    HANDLE h = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size{};
    if (!GetFileSizeEx(h, &size) || size.QuadPart != 55 * sizeof(wchar_t)) {
        CloseHandle(h); return false;
    }
    std::vector<wchar_t> data(55);
    DWORD read = 0;
    const bool ok = ReadFile(h, data.data(), static_cast<DWORD>(size.QuadPart),
                             &read, nullptr) && read == size.QuadPart;
    CloseHandle(h);
    if (!ok) return false;
    std::wstring candidate(data.begin(), data.end());
    if (!ValidEndpoint(candidate)) return false;
    *id = std::move(candidate);
    return true;
}
}
FileEndpointOperationJournal::FileEndpointOperationJournal(std::wstring dir)
    : state_directory_(std::move(dir)) {}

bool FileEndpointOperationJournal::PathFor(const std::wstring& id,
                                            std::wstring* path) const {
    if (!path || !ValidEndpoint(id)) return false;
    GUID guid{};
    if (FAILED(CLSIDFromString(id.substr(17).c_str(), &guid))) return false;
    wchar_t text[40]{};
    if (!StringFromGUID2(guid, text, 40)) return false;
    *path = state_directory_ + L"\\" + id.substr(7, 8) + L"_" + text + L".mbtxn";
    return true;
}

bool FileEndpointOperationJournal::Begin(const std::wstring& id) {
    std::wstring path;
    if (!PathFor(id, &path)) return false;
    DWORD attrs = GetFileAttributesW(state_directory_.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES || !(attrs & FILE_ATTRIBUTE_DIRECTORY))
        return false;
    HANDLE existing = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                                  nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (existing != INVALID_HANDLE_VALUE) {
        CloseHandle(existing);
        std::wstring recorded;
        return ReadJournal(path, &recorded) && recorded == id;
    }
    GUID nonce{};
    if (FAILED(CoCreateGuid(&nonce))) return false;
    wchar_t nonce_text[40]{};
    if (!StringFromGUID2(nonce, nonce_text, 40)) return false;
    const std::wstring temp = path + L"." + nonce_text + L".tmp";
    HANDLE h = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                           FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    bool ok = WriteFile(h, id.data(), 55 * sizeof(wchar_t), &written, nullptr) &&
              written == 55 * sizeof(wchar_t) && FlushFileBuffers(h);
    CloseHandle(h);
    if (!ok) { DeleteFileW(temp.c_str()); return false; }
    if (!MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_WRITE_THROUGH)) {
        const DWORD error = GetLastError();
        DeleteFileW(temp.c_str());
        if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS) {
            std::wstring recorded;
            return ReadJournal(path, &recorded) && recorded == id;
        }
        return false;
    }
    return true;
}

bool FileEndpointOperationJournal::Complete(const std::wstring& id) {
    std::wstring path;
    if (!PathFor(id, &path)) return false;
    if (DeleteFileW(path.c_str())) return true;
    return GetLastError() == ERROR_FILE_NOT_FOUND;
}

bool FileEndpointOperationJournal::LoadPending(std::vector<std::wstring>* ids) const {
    if (!ids) return false;
    ids->clear();
    const std::wstring pattern = state_directory_ + L"\\*.mbtxn";
    WIN32_FIND_DATAW data{};
    HANDLE find = FindFirstFileW(pattern.c_str(), &data);
    if (find == INVALID_HANDLE_VALUE)
        return GetLastError() == ERROR_FILE_NOT_FOUND || GetLastError() == ERROR_PATH_NOT_FOUND;
    bool ok = true;
    do {
        if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        const std::wstring path = state_directory_ + L"\\" + data.cFileName;
        std::wstring id;
        if (!ReadJournal(path, &id)) { ok = false; continue; }
        ids->push_back(std::move(id));
    } while (FindNextFileW(find, &data));
    const DWORD error = GetLastError();
    FindClose(find);
    return ok && error == ERROR_NO_MORE_FILES;
}
}
