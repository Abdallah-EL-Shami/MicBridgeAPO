#include "platform/windows/endpoint_operation_journal.h"
#include "diagnostics/diagnostic_log.h"
#include <windows.h>
#include <objbase.h>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

namespace micbridge::platform::windows {
namespace {
#pragma pack(push, 1)
struct JournalDiskRecord {
    char magic[8];
    std::uint32_t version;
    std::uint32_t record_size;
    wchar_t endpoint_id[55];
    wchar_t operation_id[38];
    std::uint32_t operation_kind;
    std::uint32_t stage;
    wchar_t temporary_key_name[64];
    std::uint32_t checksum;
};
#pragma pack(pop)

static_assert(sizeof(wchar_t) == 2, "Journal format requires Windows UTF-16 wchar_t");
static_assert(sizeof(JournalDiskRecord) == 342, "Unexpected journal record layout");
constexpr char kMagic[8] = {'M','B','J','N','L','0','0','2'};
constexpr std::uint32_t kVersion = 2;
constexpr std::size_t kLegacyRecordBytes = 55 * sizeof(wchar_t);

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

std::uint32_t Crc32(const void* bytes, std::size_t size) {
    const auto* data = static_cast<const std::uint8_t*>(bytes);
    std::uint32_t crc = 0xFFFFFFFFu;
    for (std::size_t i = 0; i < size; ++i) {
        crc ^= data[i];
        for (unsigned bit = 0; bit < 8; ++bit)
            crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
    }
    return ~crc;
}

bool GuidText(std::wstring* text) {
    if (!text) return false;
    GUID guid{};
    if (FAILED(CoCreateGuid(&guid))) return false;
    wchar_t buffer[40]{};
    if (!StringFromGUID2(guid, buffer, 40)) return false;
    *text = buffer;
    return text->size() == 38;
}

bool BuildRecord(const device::EndpointOperationIntent& intent,
                 JournalDiskRecord* record) {
    if (!record || !ValidEndpoint(intent.endpoint_id) ||
        intent.operation_id.size() != 38 ||
        intent.temporary_key_name.empty() ||
        intent.temporary_key_name.size() >= 64 ||
        intent.kind > device::EndpointOperationKind::Detach ||
        intent.stage < device::EndpointOperationStage::IntentPersisted ||
        intent.stage > device::EndpointOperationStage::BaselineKeyRestored)
        return false;
    GUID operation{};
    if (FAILED(CLSIDFromString(intent.operation_id.c_str(), &operation)))
        return false;
    const std::wstring expected_name = L"MBAPO-Txn-" + intent.operation_id;
    if (intent.temporary_key_name != expected_name) return false;

    *record = {};
    std::memcpy(record->magic, kMagic, sizeof(kMagic));
    record->version = kVersion;
    record->record_size = static_cast<std::uint32_t>(sizeof(*record));
    std::copy(intent.endpoint_id.begin(), intent.endpoint_id.end(), record->endpoint_id);
    std::copy(intent.operation_id.begin(), intent.operation_id.end(), record->operation_id);
    record->operation_kind = static_cast<std::uint32_t>(intent.kind);
    record->stage = static_cast<std::uint32_t>(intent.stage);
    std::copy(intent.temporary_key_name.begin(), intent.temporary_key_name.end(),
              record->temporary_key_name);
    record->checksum = Crc32(record, offsetof(JournalDiskRecord, checksum));
    return true;
}

bool ParseRecord(const JournalDiskRecord& disk,
                 device::EndpointOperationIntent* intent) {
    if (!intent || std::memcmp(disk.magic, kMagic, sizeof(kMagic)) != 0 ||
        disk.version != kVersion || disk.record_size != sizeof(disk) ||
        disk.checksum != Crc32(&disk, offsetof(JournalDiskRecord, checksum)))
        return false;
    const std::wstring endpoint(disk.endpoint_id, disk.endpoint_id + 55);
    const auto op_end = std::find(disk.operation_id,
                                  disk.operation_id + 38, L'\0');
    const std::wstring operation(disk.operation_id, op_end);
    const auto name_end = std::find(disk.temporary_key_name,
                                    disk.temporary_key_name + 64, L'\0');
    const std::wstring temporary(disk.temporary_key_name, name_end);
    if (!ValidEndpoint(endpoint) || operation.size() != 38 ||
        temporary != L"MBAPO-Txn-" + operation ||
        disk.operation_kind > static_cast<std::uint32_t>(device::EndpointOperationKind::Detach) ||
        disk.stage < static_cast<std::uint32_t>(device::EndpointOperationStage::IntentPersisted) ||
        disk.stage > static_cast<std::uint32_t>(device::EndpointOperationStage::BaselineKeyRestored))
        return false;
    GUID guid{};
    if (FAILED(CLSIDFromString(operation.c_str(), &guid))) return false;
    intent->endpoint_id = endpoint;
    intent->operation_id = operation;
    intent->temporary_key_name = temporary;
    intent->kind = static_cast<device::EndpointOperationKind>(disk.operation_kind);
    intent->stage = static_cast<device::EndpointOperationStage>(disk.stage);
    return true;
}

bool ReadJournal(const std::wstring& path,
                 device::EndpointOperationIntent* intent) {
    if (!intent) return false;
    HANDLE h = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"ReadRecord.Open", L"FAIL",
            L"path=" + path + L" win32=" + std::to_wstring(error));
        return false;
    }
    LARGE_INTEGER size{};
    if (!GetFileSizeEx(h, &size)) { CloseHandle(h); return false; }
    if (size.QuadPart == static_cast<LONGLONG>(kLegacyRecordBytes)) {
        std::vector<wchar_t> data(55);
        DWORD read = 0;
        const bool ok = ReadFile(h, data.data(), static_cast<DWORD>(kLegacyRecordBytes),
                                 &read, nullptr) && read == kLegacyRecordBytes;
        CloseHandle(h);
        if (!ok) return false;
        const std::wstring endpoint(data.begin(), data.end());
        if (!ValidEndpoint(endpoint)) return false;
        *intent = {};
        intent->endpoint_id = endpoint;
        return true; // Legacy V1 is readable for conservative Detach recovery only.
    }
    if (size.QuadPart != static_cast<LONGLONG>(sizeof(JournalDiskRecord))) {
        CloseHandle(h);
        return false;
    }
    JournalDiskRecord disk{};
    DWORD read = 0;
    const bool ok = ReadFile(h, &disk, sizeof(disk), &read, nullptr) &&
                    read == sizeof(disk);
    CloseHandle(h);
    return ok && ParseRecord(disk, intent);
}

bool FlushParentDirectory(const std::wstring& path) {
    const auto slash = path.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return false;
    const std::wstring directory = path.substr(0, slash);
    HANDLE h = CreateFileW(directory.c_str(), GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
        OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    const bool ok = FlushFileBuffers(h) != FALSE;
    CloseHandle(h);
    return ok;
}

bool WriteRecordAtomic(const std::wstring& path,
                       const device::EndpointOperationIntent& intent,
                       bool replace_existing) {
    JournalDiskRecord record{};
    if (!BuildRecord(intent, &record)) return false;
    std::wstring nonce;
    if (!GuidText(&nonce)) return false;
    const std::wstring temporary_path = path + L"." + nonce + L".tmp";
    HANDLE h = CreateFileW(temporary_path.c_str(), GENERIC_WRITE, 0, nullptr,
        CREATE_NEW, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    const bool flushed = WriteFile(h, &record, sizeof(record), &written, nullptr) &&
        written == sizeof(record) && FlushFileBuffers(h);
    const DWORD write_error = flushed ? ERROR_SUCCESS : GetLastError();
    CloseHandle(h);
    if (!flushed) {
        // Keep the prior published journal untouched; the failed staging file
        // is not a recovery record and can be removed safely.
        DeleteFileW(temporary_path.c_str());
        diagnostics::WriteDiagnosticLog(L"Journal", L"WriteAtomic.Flush", L"FAIL",
            L"path=" + path + L" win32=" + std::to_wstring(write_error));
        return false;
    }
    const DWORD flags = MOVEFILE_WRITE_THROUGH |
        (replace_existing ? MOVEFILE_REPLACE_EXISTING : 0);
    if (!MoveFileExW(temporary_path.c_str(), path.c_str(), flags)) {
        const DWORD error = GetLastError();
        DeleteFileW(temporary_path.c_str());
        diagnostics::WriteDiagnosticLog(L"Journal", L"WriteAtomic.Publish", L"FAIL",
            L"path=" + path + L" win32=" + std::to_wstring(error));
        return false;
    }
    // Some Windows filesystems do not permit flushing directory handles.
    // MOVEFILE_WRITE_THROUGH remains mandatory; directory flush is best effort.
    if (!FlushParentDirectory(path))
        diagnostics::WriteDiagnosticLog(L"Journal", L"WriteAtomic.DirectoryFlush",
            L"UNAVAILABLE", L"path=" + path + L" win32=" +
            std::to_wstring(GetLastError()));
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
    return Begin(id, device::EndpointOperationKind::Unspecified, nullptr);
}

bool FileEndpointOperationJournal::Begin(
    const std::wstring& id, device::EndpointOperationKind kind,
    device::EndpointOperationIntent* output) {
    return BeginInternal(id, kind, output, false);
}

bool FileEndpointOperationJournal::BeginRecovery(
    const std::wstring& id, device::EndpointOperationKind recovery_kind,
    device::EndpointOperationIntent* output) {
    if (recovery_kind != device::EndpointOperationKind::Detach) return false;
    return BeginInternal(id, recovery_kind, output, true);
}

bool FileEndpointOperationJournal::BeginInternal(
    const std::wstring& id, device::EndpointOperationKind kind,
    device::EndpointOperationIntent* output, bool recovery) {
    diagnostics::WriteDiagnosticLog(L"Journal",
        recovery ? L"BeginRecovery.Start" : L"Begin.Start",
        L"ENTER", L"endpoint=" + id);
    std::wstring path;
    if (!PathFor(id, &path)) return false;
    const DWORD attrs = GetFileAttributesW(state_directory_.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES || !(attrs & FILE_ATTRIBUTE_DIRECTORY)) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Begin.StateDirectory", L"FAIL",
            L"path=" + state_directory_ + L" win32=" + std::to_wstring(GetLastError()));
        return false;
    }
    HANDLE existing = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
        nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (existing != INVALID_HANDLE_VALUE) {
        CloseHandle(existing);
        device::EndpointOperationIntent recorded;
        const bool read_ok = ReadJournal(path, &recorded) && recorded.endpoint_id == id;
        // Begin resumes only the same typed operation. Recovery of an
        // interrupted Attach through Detach must use an explicit recovery
        // path; it must not make a new Detach Begin silently adopt/convert
        // the pending Attach intent. Legacy V1 records have no operation
        // identity and remain readable only through conservative recovery.
        const bool compatible = read_ok &&
            (recorded.operation_id.empty()
                ? (kind == device::EndpointOperationKind::Unspecified ||
                   kind == device::EndpointOperationKind::Detach)
                : (recorded.kind == kind ||
                   (recovery && kind == device::EndpointOperationKind::Detach &&
                    recorded.kind == device::EndpointOperationKind::Attach)));
        if (compatible) {
            if (output) *output = recorded;
            diagnostics::WriteDiagnosticLog(L"Journal", L"Begin.Existing", L"RESUMED",
                L"endpoint=" + id + L" path=" + path);
            return true;
        }
        diagnostics::WriteDiagnosticLog(L"Journal", L"Begin.Existing", L"FAIL",
            L"endpoint=" + id + L" incompatible_or_corrupt_record path=" + path);
        return false;
    }

    device::EndpointOperationIntent intent;
    intent.endpoint_id = id;
    intent.kind = kind;
    if (!GuidText(&intent.operation_id)) return false;
    intent.temporary_key_name = L"MBAPO-Txn-" + intent.operation_id;
    intent.stage = device::EndpointOperationStage::IntentPersisted;
    if (!WriteRecordAtomic(path, intent, false)) {
        // A concurrent creator may have published the same endpoint record.
        device::EndpointOperationIntent recorded;
        if (ReadJournal(path, &recorded) && recorded.endpoint_id == id &&
            recorded.kind == kind && !recorded.operation_id.empty()) {
            if (output) *output = recorded;
            return true;
        }
        return false;
    }
    if (output) *output = intent;
    diagnostics::WriteDiagnosticLog(L"Journal", L"Begin.Publish", L"SUCCESS",
        L"endpoint=" + id + L" operation=" + intent.operation_id +
        L" temporary_key=" + intent.temporary_key_name);
    return true;
}

bool FileEndpointOperationJournal::UpdateStage(
    const std::wstring& id, const std::wstring& operation_id,
    device::EndpointOperationStage stage) {
    std::wstring path;
    if (!PathFor(id, &path) || operation_id.size() != 38) return false;
    device::EndpointOperationIntent current;
    if (!ReadJournal(path, &current) || current.endpoint_id != id ||
        current.operation_id != operation_id ||
        stage < current.stage ||
        stage > device::EndpointOperationStage::BaselineKeyRestored ||
        (stage != current.stage &&
         static_cast<std::uint32_t>(stage) !=
             static_cast<std::uint32_t>(current.stage) + 1u))
        return false;
    current.stage = stage;
    // Atomic replacement publishes a fully flushed new record or leaves the
    // last valid pending record in place.
    return WriteRecordAtomic(path, current, true);
}

bool FileEndpointOperationJournal::Complete(const std::wstring& id) {
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Start", L"ENTER", L"endpoint=" + id);
    std::wstring path;
    if (!PathFor(id, &path)) return false;
    device::EndpointOperationIntent record;
    if (!ReadJournal(path, &record)) {
        const DWORD read_error = GetLastError();
        const DWORD attributes = GetFileAttributesW(path.c_str());
        const DWORD attributes_error =
            attributes == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_SUCCESS;
        if (attributes == INVALID_FILE_ATTRIBUTES &&
            (attributes_error == ERROR_FILE_NOT_FOUND ||
             attributes_error == ERROR_PATH_NOT_FOUND)) {
            diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate",
                L"ALREADY_ABSENT", L"endpoint=" + id + L" path=" + path);
            return true;
        }
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate", L"FAIL",
            L"endpoint=" + id + L" path=" + path +
            L" read_win32=" + std::to_wstring(read_error) +
            L" attributes_win32=" + std::to_wstring(attributes_error));
        return false;
    }
    if (record.endpoint_id != id) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate", L"FAIL",
            L"endpoint=" + id + L" path=" + path + L" reason=endpoint_mismatch");
        return false;
    }
    if (DeleteFileW(path.c_str())) {
        FlushParentDirectory(path);
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Delete", L"SUCCESS",
            L"endpoint=" + id + L" path=" + path);
        return true;
    }
    const DWORD error = GetLastError();
    const bool absent = error == ERROR_FILE_NOT_FOUND;
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Delete",
        absent ? L"ALREADY_ABSENT" : L"FAIL",
        L"endpoint=" + id + L" path=" + path + L" win32=" + std::to_wstring(error));
    return absent;
}

bool FileEndpointOperationJournal::Complete(
    const std::wstring& id, const std::wstring& operation_id) {
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Start", L"ENTER",
        L"endpoint=" + id + L" operation=" + operation_id);
    if (operation_id.size() != 38) return false;
    std::wstring path;
    if (!PathFor(id, &path)) return false;

    device::EndpointOperationIntent record;
    if (!ReadJournal(path, &record)) {
        // An absent record is idempotent only when the caller cannot be
        // confusing it with a different live operation. Since no record is
        // available to prove identity, fail closed here.
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate", L"FAIL",
            L"endpoint=" + id + L" reason=record_missing_or_invalid");
        return false;
    }
    if (record.endpoint_id != id || record.operation_id.empty() ||
        record.operation_id != operation_id) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" reason=operation_identity_mismatch");
        return false;
    }
    // Re-read immediately before deletion so a stale initial read cannot
    // authorize completion of a replacement operation.
    device::EndpointOperationIntent confirmed;
    if (!ReadJournal(path, &confirmed) ||
        confirmed.endpoint_id != id ||
        confirmed.operation_id != operation_id ||
        confirmed.kind != record.kind ||
        confirmed.stage != record.stage) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Revalidate", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id);
        return false;
    }
    if (!DeleteFileW(path.c_str())) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Delete", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" win32=" + std::to_wstring(error));
        return false;
    }
    FlushParentDirectory(path);
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Delete", L"SUCCESS",
        L"endpoint=" + id + L" operation=" + operation_id);
    return true;
}

bool FileEndpointOperationJournal::LoadPendingRecords(
    std::vector<device::EndpointOperationIntent>* intents) const {
    if (!intents) return false;
    intents->clear();
    const std::wstring pattern = state_directory_ + L"\\*.mbtxn";
    WIN32_FIND_DATAW data{};
    HANDLE find = FindFirstFileW(pattern.c_str(), &data);
    if (find == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
    }
    bool ok = true;
    do {
        if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        const std::wstring path = state_directory_ + L"\\" + data.cFileName;
        device::EndpointOperationIntent intent;
        if (!ReadJournal(path, &intent)) {
            diagnostics::WriteDiagnosticLog(L"Journal", L"LoadPending.ReadRecord", L"CORRUPT",
                L"path=" + path + L" action=fail_closed");
            ok = false;
            continue;
        }
        intents->push_back(std::move(intent));
    } while (FindNextFileW(find, &data));
    const DWORD error = GetLastError();
    FindClose(find);
    return ok && error == ERROR_NO_MORE_FILES;
}

bool FileEndpointOperationJournal::LoadPending(std::vector<std::wstring>* ids) const {
    if (!ids) return false;
    ids->clear();
    std::vector<device::EndpointOperationIntent> intents;
    if (!LoadPendingRecords(&intents)) return false;
    for (const auto& intent : intents) ids->push_back(intent.endpoint_id);
    return true;
}

} // namespace micbridge::platform::windows
