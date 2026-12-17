#include "platform/windows/endpoint_operation_journal.h"
#include <windows.h>
#include <objbase.h>
#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>

using micbridge::platform::windows::FileEndpointOperationJournal;

namespace {
bool Check(bool value, const char* message) {
    if (!value) std::cerr << "FAIL: " << message << "\n";
    return value;
}
std::wstring TempDirectory() {
    wchar_t temp[MAX_PATH]{};
    if (!GetTempPathW(MAX_PATH, temp)) return {};
    GUID id{};
    if (FAILED(CoCreateGuid(&id))) return {};
    wchar_t guid[40]{};
    if (!StringFromGUID2(id, guid, 40)) return {};
    std::wstring path = std::wstring(temp) + L"MicBridgeJournal-" + guid;
    return CreateDirectoryW(path.c_str(), nullptr) ? path : std::wstring{};
}
}
int wmain() {
    const std::wstring dir = TempDirectory();
    if (!Check(!dir.empty(), "temporary journal directory")) return 1;
    const std::wstring endpoint =
        L"{0.0.1.00000001}.{11111111-2222-3333-4444-555555555555}";
    const std::wstring invalid = L"{0.0.1.00000001}.{NOT-A-GUID}";
    const std::wstring journal_path =
        dir + L"\\00000001_{11111111-2222-3333-4444-555555555555}.mbtxn";
    bool ok = true;
    {
        FileEndpointOperationJournal journal(dir);
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.empty(),
                    "empty journal directory is clean");
        ok &= Check(!journal.Begin(invalid),
                    "malformed endpoint identity is rejected");
        ok &= Check(journal.Begin(endpoint),
                    "intent is durably created");
        ok &= Check(journal.Begin(endpoint),
                    "same endpoint intent is idempotent");
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1 &&
                    pending.front() == endpoint,
                    "pending endpoint is enumerated");
    }
    // Recreate the journal object to model a new process opening the same
    // ProgramData state directory after a crash/restart.
    {
        FileEndpointOperationJournal restarted(dir);
        std::vector<std::wstring> pending;
        ok &= Check(restarted.LoadPending(&pending) && pending.size() == 1 &&
                    pending.front() == endpoint,
                    "pending intent survives journal object/process restart");
        ok &= Check(restarted.Complete(endpoint),
                    "completed transaction removes its journal");
        ok &= Check(restarted.LoadPending(&pending) && pending.empty(),
                    "completed transaction is no longer pending");
        ok &= Check(restarted.Complete(endpoint),
                    "completion is idempotent when record is already absent");
    }

    // A corrupt record must fail closed: startup must not silently skip it
    // and then permit new endpoint mutations.
    HANDLE h = CreateFileW(journal_path.c_str(), GENERIC_WRITE, 0, nullptr,
                           CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    ok &= Check(h != INVALID_HANDLE_VALUE, "create corrupt journal fixture");
    if (h != INVALID_HANDLE_VALUE) {
        const char corrupt[] = "not-a-valid-endpoint-journal";
        DWORD written = 0;
        ok &= Check(WriteFile(h, corrupt, sizeof(corrupt), &written, nullptr) &&
                    written == sizeof(corrupt), "write corrupt journal fixture");
        FlushFileBuffers(h);
        CloseHandle(h);
    }
    {
        FileEndpointOperationJournal restarted(dir);
        std::vector<std::wstring> pending;
        ok &= Check(!restarted.LoadPending(&pending),
                    "corrupt journal blocks startup recovery");
    }
    DeleteFileW(journal_path.c_str());
    RemoveDirectoryW(dir.c_str());
    if (!ok) return 1;
    std::cout << "PASS: durable journal, restart persistence, idempotent begin/complete, endpoint validation and corrupt-record fail-closed behavior.\n";
    return 0;
}
