#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objbase.h>

#include "app/apo_command_service.h"
#include "app/apo_verification_service.h"
#include "diagnostics/diagnostic_log.h"
#include "platform/windows/endpoint_baseline_store.h"
#include "platform/windows/endpoint_operation_journal.h"
#include "platform/windows/windows_apo_registration.h"
#include "platform/windows/windows_endpoint_registry.h"
#include "platform/windows/windows_endpoint_validator.h"
#include "device/capture_endpoint_enumerator.h"
#include <mmdeviceapi.h>

#include <iostream>
#include <string>
#include <vector>

using namespace micbridge;

namespace {
constexpr int kExitSuccess = 0;
constexpr int kExitUsage = 2;
constexpr int kExitNotElevated = 3;
constexpr int kExitComInitialization = 4;
constexpr int kExitRegistration = 5;
constexpr int kExitBinding = 6;
constexpr int kExitRollback = 7;
constexpr int kExitRuntime = 8;

class ComApartment final {
public:
    ComApartment() : result_(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {}
    ~ComApartment() { if (SUCCEEDED(result_)) CoUninitialize(); }
    HRESULT Result() const noexcept { return result_; }
private:
    HRESULT result_;
};

// Serialize all elevated attach/detach/recovery commands across processes.
// The product CLSID scopes the mutex name to MicBridgeAPO only.
class EndpointOperationMutex final {
public:
    EndpointOperationMutex() {
        handle_ = CreateMutexW(nullptr, FALSE,
            L"Global\\MicBridgeAPO-{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}");
        if (!handle_) return;
        const DWORD wait = WaitForSingleObject(handle_, INFINITE);
        acquired_ = wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED;
        if (!acquired_) {
            CloseHandle(handle_);
            handle_ = nullptr;
        }
    }
    ~EndpointOperationMutex() {
        if (handle_) {
            if (acquired_) ReleaseMutex(handle_);
            CloseHandle(handle_);
        }
    }
    bool Acquired() const noexcept { return acquired_; }
    EndpointOperationMutex(const EndpointOperationMutex&) = delete;
    EndpointOperationMutex& operator=(const EndpointOperationMutex&) = delete;
private:
    HANDLE handle_ = nullptr;
    bool acquired_ = false;
};

class WindowsRegistrationAdapter final : public app::IApoRegistration {
public:
    app::RegistrationOperationResult IsRegisteredFor(
        const std::wstring& path, bool* registered) override {
        const auto result = registration_.IsRegisteredFor(path, registered);
        return Map(result);
    }
    app::RegistrationOperationResult Register(const std::wstring& path) override {
        return Map(registration_.Register(path));
    }
    app::RegistrationOperationResult UnregisterIfMatches(
        const std::wstring& path) override {
        return Map(registration_.UnregisterIfMatches(path));
    }
private:
    static app::RegistrationOperationResult Map(
        platform::windows::ApoRegistrationResult result) {
        using Source = platform::windows::ApoRegistrationResult;
        if (result == Source::Success) return app::RegistrationOperationResult::Success;
        if (result == Source::Conflict) return app::RegistrationOperationResult::Conflict;
        return app::RegistrationOperationResult::Failure;
    }
    platform::windows::WindowsApoRegistration registration_;
};

class WindowsBindingAdapter final : public app::IEndpointBinding, public app::IEndpointBindingInventory {
public:
    explicit WindowsBindingAdapter(const std::wstring& state_directory)
        : baselines_(state_directory), journal_(state_directory),
          manager_(registry_, baselines_, validator_, &journal_) {}

    bool RecoverPendingOperations() {
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.Begin", L"ENTER",
            L"loading durable endpoint operation records");
        std::vector<std::wstring> pending;
        if (!journal_.LoadPending(&pending)) {
            diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.LoadJournal", L"FAIL",
                L"journal enumeration or validation failed; new mutations must remain blocked");
            return false;
        }
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.LoadJournal",
            pending.empty() ? L"EMPTY" : L"PENDING",
            L"pending_count=" + std::to_wstring(pending.size()));
        for (size_t index = 0; index < pending.size(); ++index) {
            const auto& endpoint_id = pending[index];
            diagnostics::WriteDiagnosticLog(L"Recovery", L"Endpoint.Begin", L"ENTER",
                L"index=" + std::to_wstring(index + 1) + L" total=" +
                std::to_wstring(pending.size()) + L" endpoint=" + endpoint_id +
                L" action=retry_idempotent_detach");
            const device::BindingResult result = manager_.Detach(endpoint_id);
            if (result != device::BindingResult::Success) {
                diagnostics::WriteDiagnosticLog(L"Recovery", L"Endpoint.Detach", L"FAIL",
                    L"endpoint=" + endpoint_id + L" binding_result=" +
                    std::to_wstring(static_cast<int>(result)) +
                    L" action=retain_journal_block_new_mutations");
                return false;
            }
            diagnostics::WriteDiagnosticLog(L"Recovery", L"Endpoint.Detach", L"SUCCESS",
                L"endpoint=" + endpoint_id + L" journal_completion=confirmed");
        }
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.Complete", L"SUCCESS",
            L"recovered_count=" + std::to_wstring(pending.size()));
        return true;
    }

    bool FindMicBridgeEndpoints(std::vector<std::wstring>* endpoint_ids) override {
        if (!endpoint_ids) return false;
        endpoint_ids->clear();
        std::vector<device::CaptureEndpoint> endpoints;
        const HRESULT hr = device::EnumerateCaptureEndpoints(DEVICE_STATEMASK_ALL, &endpoints);
        if (FAILED(hr)) return false;
        for (const auto& endpoint : endpoints) {
            std::optional<device::RegistryValue> composite;
            if (!registry_.ReadValue(endpoint.id, device::kCompositeFxValue, &composite)) {
                endpoint_ids->clear();
                return false;
            }
            if (!composite) continue;
            if (composite->kind != device::RegistryValueKind::MultiString) {
                endpoint_ids->clear();
                return false;
            }
            for (const auto& clsid : composite->multi_string_value) {
                if (_wcsicmp(clsid.c_str(), device::kMicBridgeClsid) == 0) {
                    endpoint_ids->push_back(endpoint.id);
                    break;
                }
            }
        }
        return true;
    }

    device::BindingResult Attach(const std::wstring& endpoint_id) override {
        return manager_.Attach(endpoint_id);
    }
    device::BindingResult Detach(const std::wstring& endpoint_id) override {
        return manager_.Detach(endpoint_id);
    }
private:
    platform::windows::WindowsEndpointRegistry registry_;
    platform::windows::FileEndpointBaselineStore baselines_;
    platform::windows::WindowsEndpointValidator validator_;
    platform::windows::FileEndpointOperationJournal journal_;
    device::EndpointBindingManager manager_;
};

bool IsElevated() {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
        diagnostics::WriteDiagnosticLog(L"CLI", L"Elevation.OpenProcessToken", L"FAIL",
            L"win32=" + std::to_wstring(GetLastError()));
        return false;
    }
    TOKEN_ELEVATION elevation{};
    DWORD size = 0;
    const BOOL ok = GetTokenInformation(token, TokenElevation, &elevation,
                                        sizeof(elevation), &size);
    const DWORD error = ok ? ERROR_SUCCESS : GetLastError();
    CloseHandle(token);
    if (!ok) {
        diagnostics::WriteDiagnosticLog(L"CLI", L"Elevation.GetTokenInformation", L"FAIL",
            L"win32=" + std::to_wstring(error));
        return false;
    }
    diagnostics::WriteDiagnosticLog(L"CLI", L"Elevation.Check",
        elevation.TokenIsElevated ? L"SUCCESS" : L"BLOCKED",
        L"elevated=" + std::to_wstring(elevation.TokenIsElevated ? 1 : 0));
    return elevation.TokenIsElevated != 0;
}

bool GetExecutableDirectory(std::wstring* directory) {
    if (!directory) return false;
    std::vector<wchar_t> buffer(32768, L'\0');
    const DWORD length = GetModuleFileNameW(nullptr, buffer.data(),
                                             static_cast<DWORD>(buffer.size()));
    if (!length || length >= buffer.size()) return false;
    std::wstring path(buffer.data(), length);
    const size_t slash = path.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return false;
    *directory = path.substr(0, slash);
    return true;
}

bool EnsureDirectoryTree(const std::wstring& path) {
    if (path.empty()) return false;
    const DWORD existing = GetFileAttributesW(path.c_str());
    if (existing != INVALID_FILE_ATTRIBUTES)
        return (existing & FILE_ATTRIBUTE_DIRECTORY) != 0;

    const size_t slash = path.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
        const std::wstring parent = path.substr(0, slash);
        if (!parent.empty() && parent.back() != L':') {
            if (!EnsureDirectoryTree(parent)) return false;
        }
    }
    if (CreateDirectoryW(path.c_str(), nullptr)) return true;
    const DWORD error = GetLastError();
    if (error != ERROR_ALREADY_EXISTS) return false;
    const DWORD attributes = GetFileAttributesW(path.c_str());
    return attributes != INVALID_FILE_ATTRIBUTES &&
           (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

bool GetStateDirectory(std::wstring* directory) {
    if (!directory) return false;
    DWORD needed = GetEnvironmentVariableW(L"ProgramData", nullptr, 0);
    if (!needed || needed > 32767) return false;
    std::vector<wchar_t> buffer(needed, L'\0');
    const DWORD length = GetEnvironmentVariableW(L"ProgramData",
        buffer.data(), static_cast<DWORD>(buffer.size()));
    if (!length || length >= buffer.size()) return false;
    *directory = std::wstring(buffer.data(), length) + L"\\MicBridgeAPO\\State";
    return EnsureDirectoryTree(*directory);
}

void PrintUsage() {
    std::wcerr << L"Usage: MicBridgeClean.exe <attach|detach|verify> --endpoint-id <capture-endpoint-id>\\n"
                 << L"       MicBridgeClean.exe uninstall\\n";
}

int ExitFor(app::ApoCommandResult result) {
    switch (result) {
    case app::ApoCommandResult::Success: return kExitSuccess;
    case app::ApoCommandResult::InvalidArgument: return kExitUsage;
    case app::ApoCommandResult::RegistrationFailure: return kExitRegistration;
    case app::ApoCommandResult::BindingFailure: return kExitBinding;
    case app::ApoCommandResult::RollbackFailure: return kExitRollback;
    }
    return kExitRuntime;
}
}

int wmain(int argc, wchar_t* argv[]) {
    diagnostics::InitializeDiagnosticLog();
    const std::wstring operation = argc >= 2 ? argv[1] : L"";
    const bool uninstall_command = operation == L"uninstall" && argc == 2;
    const bool endpoint_command = argc == 4 &&
        (operation == L"attach" || operation == L"detach" || operation == L"verify") &&
        std::wstring(argv[2]) == L"--endpoint-id" && !std::wstring(argv[3]).empty();
    if (!uninstall_command && !endpoint_command) {
        diagnostics::WriteDiagnosticLog(L"CLI", L"Command.Validate", L"BLOCKED",
            L"Invalid command line; argc=" + std::to_wstring(argc));
        PrintUsage();
        return kExitUsage;
    }
    const std::wstring endpoint_id = endpoint_command ? argv[3] : L"";
    diagnostics::WriteDiagnosticLog(L"CLI", L"Command.Start", L"ENTER", operation + L" endpointId=" + endpoint_id);
    if (operation == L"verify") {
        // Read-only verification uses the same independently testable service
        // as the portable regression suite; no elevation or state writes.
        ComApartment verify_apartment;
        if (FAILED(verify_apartment.Result())) {
            diagnostics::WriteDiagnosticLog(L"CLI", L"Verify.CoInitializeEx", L"FAIL",
                L"hr=" + std::to_wstring(static_cast<unsigned long>(verify_apartment.Result())));
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"ComInitializationFailed\"}\n";
            return 11;
        }
        std::wstring executable_directory;
        if (!GetExecutableDirectory(&executable_directory)) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"ExecutablePathUnavailable\"}\n";
            return 11;
        }
        const std::wstring dll_path = executable_directory + L"\\MicBridgeAPO.dll";
        const DWORD dll_attributes = GetFileAttributesW(dll_path.c_str());
        const bool dll_exists = dll_attributes != INVALID_FILE_ATTRIBUTES &&
            (dll_attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;

        platform::windows::WindowsEndpointRegistry endpoint_registry;
        platform::windows::WindowsEndpointValidator endpoint_validator;
        WindowsRegistrationAdapter registration;
        app::ApoVerificationService verification(
            endpoint_registry, endpoint_validator, registration);
        const app::ApoVerificationResult result =
            verification.Verify(endpoint_id, dll_path, dll_exists);
        const wchar_t* diagnostic_outcome =
            result.status == app::ApoVerificationStatus::Verified ? L"VERIFIED" :
            (result.status == app::ApoVerificationStatus::NotApplied ? L"NOT_APPLIED" : L"INCONSISTENT");
        diagnostics::WriteDiagnosticLog(L"CLI", L"Verify.Complete", diagnostic_outcome,
            endpoint_id + L" detail=" + result.detail);
        const wchar_t* status = L"Inconsistent";
        int exit_code = 11;
        if (result.status == app::ApoVerificationStatus::Verified) {
            status = L"Verified";
            exit_code = 0;
        } else if (result.status == app::ApoVerificationStatus::NotApplied) {
            status = L"NotApplied";
            exit_code = 10;
        }
        std::wcout << L"{\"status\":\"" << status
                   << L"\",\"detail\":\"" << result.detail << L"\"}\n";
        return exit_code;
    }

    if (!IsElevated()) {
        std::wcerr << L"MicBridgeClean requires an elevated administrator token.\n";
        return kExitNotElevated;
    }

    ComApartment apartment;
    if (FAILED(apartment.Result())) {
        diagnostics::WriteDiagnosticLog(L"CLI", L"Command.CoInitializeEx", L"FAIL",
            L"hr=" + std::to_wstring(static_cast<unsigned long>(apartment.Result())));
        std::wcerr << L"COM initialization failed: 0x" << std::hex
                   << static_cast<unsigned long>(apartment.Result()) << L"\n";
        return kExitComInitialization;
    }

    // Recovery and the requested mutation must share one cross-process
    // critical section. An abandoned mutex means the previous process ended
    // unexpectedly; startup recovery below runs before any new mutation.
    EndpointOperationMutex operation_mutex;
    if (!operation_mutex.Acquired()) {
        diagnostics::WriteDiagnosticLog(L"Recovery", L"OperationMutex", L"FAIL",
            L"Could not acquire the MicBridge endpoint-operation mutex.");
        std::wcerr << L"Could not serialize MicBridge endpoint operations. No changes were made.\\n";
        return kExitRuntime;
    }

    std::wstring executable_directory, state_directory;
    if (!GetExecutableDirectory(&executable_directory) ||
        !GetStateDirectory(&state_directory)) {
        diagnostics::WriteDiagnosticLog(L"CLI", L"Command.ResolvePaths", L"FAIL",
            L"win32=" + std::to_wstring(GetLastError()));
        std::wcerr << L"Could not resolve the application or ProgramData state directory.\n";
        return kExitRuntime;
    }

    WindowsRegistrationAdapter registration;
    WindowsBindingAdapter binding(state_directory);
    if (!binding.RecoverPendingOperations()) {
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup", L"FAIL",
            L"Pending endpoint operation could not be safely recovered; refusing new mutations.");
        std::wcerr << L"An interrupted MicBridge operation needs recovery. No new changes were made.\n";
        return kExitRuntime;
    }
    diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup", L"SUCCESS",
        L"No pending endpoint operations remain.");

    // Detach and recovery must remain available even if an update or damaged
    // installation has temporarily removed the APO DLL. Only Attach needs it.
    const std::wstring dll_path = executable_directory + L"\\MicBridgeAPO.dll";
    if (operation == L"attach") {
        const DWORD dll_attributes = GetFileAttributesW(dll_path.c_str());
        if (dll_attributes == INVALID_FILE_ATTRIBUTES ||
            (dll_attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
            std::wcerr << L"MicBridgeAPO.dll was not found beside MicBridgeClean.exe.\n";
            return kExitRuntime;
        }
    }

    app::ApoCommandService commands(registration, binding);

    const app::ApoCommandResult result = uninstall_command
        ? commands.Uninstall(dll_path, binding)
        : (operation == L"attach"
            ? commands.Attach(endpoint_id, dll_path)
            : commands.Detach(endpoint_id));

    if (result == app::ApoCommandResult::Success) {
        if (uninstall_command) {
            std::wcout << L"MicBridge endpoint references were removed and the CLSID-scoped COM baseline was restored.\\n"
                       << L"Application files and ProgramData state were retained for the separate cleanup stage.\\n";
        } else {
            std::wcout << (operation == L"attach"
                ? L"MicBridge APO registered and attached to the selected endpoint.\\n"
                : L"MicBridge APO detached from the selected endpoint; global COM registration retained.\\n");
        }
    } else {
        std::wcerr << L"MicBridge operation failed (code "
                   << static_cast<int>(result) << L").\n";
    }
    diagnostics::WriteDiagnosticLog(L"CLI", L"Command.Complete", result == app::ApoCommandResult::Success ? L"SUCCESS" : L"FAIL", operation + L" endpointId=" + endpoint_id + L" result=" + std::to_wstring(static_cast<int>(result)));
    return ExitFor(result);
}
