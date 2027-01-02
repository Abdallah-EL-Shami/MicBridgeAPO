#include "platform/windows/endpoint_operation_journal.h"
#include "diagnostics/diagnostic_log.h"
#include <windows.h>
#include <objbase.h>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>
#if defined(MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
#include <cstdio>
#endif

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

bool ReadJournalHandle(HANDLE h,
                       device::EndpointOperationIntent* intent) {
    if (h == INVALID_HANDLE_VALUE || !intent) return false;
    LARGE_INTEGER size{};
    if (!GetFileSizeEx(h, &size)) return false;
    if (size.QuadPart == static_cast<LONGLONG>(kLegacyRecordBytes)) {
        std::vector<wchar_t> data(55);
        DWORD read = 0;
        const bool ok = ReadFile(h, data.data(),
            static_cast<DWORD>(kLegacyRecordBytes), &read, nullptr) &&
            read == kLegacyRecordBytes;
        if (!ok) return false;
        const std::wstring endpoint(data.begin(), data.end());
        if (!ValidEndpoint(endpoint)) return false;
        *intent = {};
        intent->endpoint_id = endpoint;
        return true;
    }
    if (size.QuadPart != static_cast<LONGLONG>(sizeof(JournalDiskRecord)))
        return false;
    JournalDiskRecord disk{};
    DWORD read = 0;
    return ReadFile(h, &disk, sizeof(disk), &read, nullptr) &&
           read == sizeof(disk) && ParseRecord(disk, intent);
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
    const bool ok = ReadJournalHandle(h, intent);
    CloseHandle(h);
    return ok;
}

class JournalUpdateLock {
public:
    explicit JournalUpdateLock(const std::wstring& endpoint_id) {
        const std::wstring name = L"Local\\MicBridgeAPO.JournalUpdate." + endpoint_id;
        handle_ = CreateMutexW(nullptr, FALSE, name.c_str());
        if (!handle_) return;
        const DWORD wait = WaitForSingleObject(handle_, INFINITE);
        acquired_ = wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED;
        if (!acquired_) {
            CloseHandle(handle_);
            handle_ = nullptr;
        }
    }
    ~JournalUpdateLock() {
        if (handle_) {
            if (acquired_) ReleaseMutex(handle_);
            CloseHandle(handle_);
        }
    }
    bool acquired() const { return acquired_; }
    JournalUpdateLock(const JournalUpdateLock&) = delete;
    JournalUpdateLock& operator=(const JournalUpdateLock&) = delete;
private:
    HANDLE handle_ = nullptr;
    bool acquired_ = false;
};

bool FlushParentDirectory(const std::wstring& path);

#if defined(MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
void WriteJournalRetirementTrace(const wchar_t* phase,
                                 unsigned attempt,
                                 const std::wstring& operation_id,
                                 const std::wstring& path,
                                 DWORD error) {
    std::fprintf(stderr,
        "[JournalRetireTrace] phase=%ls attempt=%u operation=%ls path=%ls win32=%lu\\n",
        phase, attempt, operation_id.c_str(), path.c_str(),
        static_cast<unsigned long>(error));
    std::fflush(stderr);
}
#endif

bool RetireJournalHandle(HANDLE h, const std::wstring& path,
                         const std::wstring& operation_id) {
    if (h == INVALID_HANDLE_VALUE || operation_id.size() != 38) return false;

    // A completed tombstone is only an implementation detail, not the
    // operation identity. Never let a stale tombstone from an earlier
    // retirement attempt block completion of the currently validated record.
    // Use a fresh non-replacing destination while retaining the exact
    // OperationId validation performed by the caller.
    for (unsigned attempt = 0; attempt < 4; ++attempt) {
        std::wstring retirement_id;
        if (!GuidText(&retirement_id)) return false;
        const std::wstring retired_path =
            path + L"." + retirement_id + L".completed";
        const std::size_t name_bytes = retired_path.size() * sizeof(wchar_t);
        const std::size_t info_bytes =
            offsetof(FILE_RENAME_INFO, FileName) + name_bytes;
        std::vector<std::uint8_t> storage(info_bytes, 0);
        auto* rename = reinterpret_cast<FILE_RENAME_INFO*>(storage.data());
        rename->ReplaceIfExists = FALSE;
        rename->RootDirectory = nullptr;
        rename->FileNameLength = static_cast<DWORD>(name_bytes);
        std::memcpy(rename->FileName, retired_path.data(), name_bytes);
        if (!SetFileInformationByHandle(h, FileRenameInfo, rename,
                                        static_cast<DWORD>(info_bytes))) {
            const DWORD error = GetLastError();
#if defined(MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
            WriteJournalRetirementTrace(
                (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS)
                    ? L"collision" : L"rename_failure",
                attempt + 1, operation_id, retired_path, error);
#endif
            if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS)
                continue;
            diagnostics::WriteDiagnosticLog(
                L"Journal", L"Retire.Rename", L"FAIL",
                L"operation=" + operation_id + L" win32=" +
                    std::to_wstring(error));
            return false;
        }

#if defined(MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
        WriteJournalRetirementTrace(
            L"rename_success", attempt + 1, operation_id, retired_path,
            ERROR_SUCCESS);
#endif
        // The exact validated file object has now been atomically moved out
        // of the pending *.mbtxn namespace. Cleanup is best-effort; a leftover
        // completed tombstone is never rediscovered as a pending operation.
        if (DeleteFileW(retired_path.c_str()))
            FlushParentDirectory(path);
        return true;
    }
#if defined(MICROBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
    WriteJournalRetirementTrace(
        L"collision_limit", 4, operation_id, path, GetLastError());
#endif
    diagnostics::WriteDiagnosticLog(L"Journal", L"Retire.Rename", L"FAIL",
        L"operation=" + operation_id + L" reason=retirement_name_collisions");
    return false;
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
    device::EndpointOperationStage expected_stage,
    device::EndpointOperationStage next_stage) {
    std::wstring path;
    if (!PathFor(id, &path) || operation_id.size() != 38) return false;

    // Serialize stage writers and completion for this endpoint across
    // processes. A stale caller must never publish over a newer stage.
    JournalUpdateLock update_lock(id);
    if (!update_lock.acquired()) return false;

    device::EndpointOperationIntent current;
    if (!ReadJournal(path, &current) || current.endpoint_id != id ||
        current.operation_id != operation_id ||
        current.stage != expected_stage ||
        expected_stage < device::EndpointOperationStage::IntentPersisted ||
        expected_stage > device::EndpointOperationStage::BaselineKeyRestored ||
        next_stage < expected_stage ||
        next_stage > device::EndpointOperationStage::BaselineKeyRestored ||
        (next_stage != expected_stage &&
         static_cast<std::uint32_t>(next_stage) !=
             static_cast<std::uint32_t>(expected_stage) + 1u))
        return false;

    current.stage = next_stage;
    // The endpoint mutex covers compare + atomic replacement. Concurrent
    // compliant writers therefore cannot both advance from one expected stage.
    return WriteRecordAtomic(path, current, true);
}

bool FileEndpointOperationJournal::Complete(const std::wstring& id) {
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Start", L"ENTER",
        L"endpoint=" + id + L" mode=legacy_only");
    std::wstring path;
    if (!PathFor(id, &path)) return false;
    HANDLE h = CreateFileW(path.c_str(), GENERIC_READ | DELETE,
        FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND)
            return true;
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Open", L"FAIL",
            L"endpoint=" + id + L" win32=" + std::to_wstring(error));
        return false;
    }
    device::EndpointOperationIntent record;
    if (!ReadJournalHandle(h, &record) || record.endpoint_id != id ||
        !record.operation_id.empty()) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate", L"FAIL",
            L"endpoint=" + id +
            L" reason=invalid_or_typed_record_requires_operation_identity");
        CloseHandle(h);
        return false;
    }
    std::wstring retirement_id;
    if (!GuidText(&retirement_id) ||
        !RetireJournalHandle(h, path, retirement_id)) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Rename", L"FAIL",
            L"endpoint=" + id + L" win32=" + std::to_wstring(error));
        CloseHandle(h);
        return false;
    }
    CloseHandle(h);
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Rename", L"SUCCESS",
        L"endpoint=" + id + L" mode=legacy_only");
    return true;
}

bool FileEndpointOperationJournal::Complete(
    const std::wstring& id, const std::wstring& operation_id,
    device::EndpointOperationKind kind,
    device::EndpointOperationStage stage) {
    JournalUpdateLock update_lock(id);
    if (!update_lock.acquired()) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Lock", L"FAIL",
            L"endpoint=" + id + L" win32=" + std::to_wstring(GetLastError()));
        return false;
    }
    if (operation_id.size() != 38 ||
        kind > device::EndpointOperationKind::Detach ||
        stage < device::EndpointOperationStage::IntentPersisted ||
        stage > device::EndpointOperationStage::BaselineKeyRestored) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Arguments", L"FAIL",
            L"endpoint=" + id + L" operation_length=" +
            std::to_wstring(operation_id.size()) + L" kind=" +
            std::to_wstring(static_cast<unsigned>(kind)) + L" stage=" +
            std::to_wstring(static_cast<unsigned>(stage)));
        return false;
    }

    std::wstring path;
    if (!PathFor(id, &path)) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Path", L"FAIL",
            L"endpoint=" + id);
        return false;
    }
    HANDLE h = CreateFileW(path.c_str(), GENERIC_READ | DELETE,
        FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Open", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" win32=" + std::to_wstring(error) + L" path=" + path);
        return false;
    }

    device::EndpointOperationIntent record;
    if (!ReadJournalHandle(h, &record) || record.endpoint_id != id ||
        record.operation_id != operation_id || record.kind != kind ||
        record.stage != stage) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Validate", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" reason=identity_kind_or_stage_mismatch");
        CloseHandle(h);
        return false;
    }

    if (!RetireJournalHandle(h, path, operation_id)) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Rename", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" win32=" + std::to_wstring(error));
        CloseHandle(h);
        return false;
    }
    CloseHandle(h);
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Typed.Rename", L"SUCCESS",
        L"endpoint=" + id + L" operation=" + operation_id);
    return true;
}

bool FileEndpointOperationJournal::Complete(
    const std::wstring& id, const std::wstring& operation_id) {
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Start", L"ENTER",
        L"endpoint=" + id + L" operation=" + operation_id);
    if (operation_id.size() != 38) return false;
    std::wstring path;
    if (!PathFor(id, &path)) return false;

    // Open the exact journal object with DELETE access and without
    // FILE_SHARE_DELETE/FILE_SHARE_WRITE. The held handle prevents a same-path
    // replacement between identity validation and disposition.
    HANDLE h = CreateFileW(path.c_str(), GENERIC_READ | DELETE,
        FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Open", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" win32=" + std::to_wstring(error));
        return false;
    }
    device::EndpointOperationIntent record;
    if (!ReadJournalHandle(h, &record) || record.endpoint_id != id ||
        record.operation_id.empty() || record.operation_id != operation_id) {
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Validate", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" reason=operation_identity_mismatch_or_invalid_record");
        CloseHandle(h);
        return false;
    }
    if (!RetireJournalHandle(h, path, operation_id)) {
        const DWORD error = GetLastError();
        diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Rename", L"FAIL",
            L"endpoint=" + id + L" operation=" + operation_id +
            L" win32=" + std::to_wstring(error));
        CloseHandle(h);
        return false;
    }
    CloseHandle(h);
    diagnostics::WriteDiagnosticLog(L"Journal", L"Complete.Rename", L"SUCCESS",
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
