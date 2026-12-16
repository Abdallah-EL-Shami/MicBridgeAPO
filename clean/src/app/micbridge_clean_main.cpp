#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objbase.h>

#include "app/apo_command_service.h"
#include "platform/windows/endpoint_baseline_store.h"
#include "platform/windows/windows_apo_registration.h"
#include "platform/windows/windows_endpoint_registry.h"
#include "platform/windows/windows_endpoint_validator.h"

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

class WindowsBindingAdapter final : public app::IEndpointBinding {
public:
    explicit WindowsBindingAdapter(const std::wstring& state_directory)
        : baselines_(state_directory) {}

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
    device::EndpointBindingManager manager_{registry_, baselines_, validator_};
};

bool IsElevated() {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    TOKEN_ELEVATION elevation{};
    DWORD size = 0;
    const BOOL ok = GetTokenInformation(token, TokenElevation, &elevation,
                                        sizeof(elevation), &size);
    CloseHandle(token);
    return ok && elevation.TokenIsElevated != 0;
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
    std::wcerr << L"Usage: MicBridgeClean.exe <attach|detach> --endpoint-id <capture-endpoint-id>\n";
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
    if (argc != 4 ||
        (std::wstring(argv[1]) != L"attach" && std::wstring(argv[1]) != L"detach" &&
         std::wstring(argv[1]) != L"verify") ||
        std::wstring(argv[2]) != L"--endpoint-id" ||
        std::wstring(argv[3]).empty()) {
        PrintUsage();
        return kExitUsage;
    }

    const std::wstring operation(argv[1]);
    const std::wstring endpoint_id(argv[3]);
    if (operation == L"verify") {
        std::wstring executable_directory;
        if (!GetExecutableDirectory(&executable_directory)) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"ExecutablePathUnavailable\"}\\n";
            return 11;
        }
        const std::wstring dll_path = executable_directory + L"\\MicBridgeAPO.dll";
        std::wstring guid_text;
        if (endpoint_id.size() != 55 || endpoint_id.compare(0, 7, L"{0.0.1.") != 0 ||
            endpoint_id[15] != L'}' || endpoint_id[16] != L'.' ||
            endpoint_id[17] != L'{') {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"InvalidEndpointId\"}\\n";
            return 11;
        }
        GUID endpoint_guid{};
        if (FAILED(CLSIDFromString(endpoint_id.substr(17).c_str(), &endpoint_guid))) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"InvalidEndpointId\"}\\n";
            return 11;
        }
        wchar_t guid_buffer[40]{};
        if (!StringFromGUID2(endpoint_guid, guid_buffer, 40)) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"InvalidEndpointId\"}\\n";
            return 11;
        }
        const std::wstring capture_key =
            L"SOFTWARE\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\MMDevices\\\\Audio\\\\Capture\\" + std::wstring(guid_buffer);
        HKEY device_key = nullptr;
        LONG status = RegOpenKeyExW(HKEY_LOCAL_MACHINE, capture_key.c_str(), 0, KEY_QUERY_VALUE, &device_key);
        if (status != ERROR_SUCCESS) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"EndpointRegistryReadFailed\"}\\n";
            return 11;
        }
        DWORD device_state = 0, type = 0, bytes = sizeof(device_state);
        status = RegQueryValueExW(device_key, L"DeviceState", nullptr, &type,
            reinterpret_cast<BYTE*>(&device_state), &bytes);
        RegCloseKey(device_key);
        if (status != ERROR_SUCCESS || type != REG_DWORD || bytes != sizeof(device_state) || device_state != 1) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"EndpointNotActiveOrUnreadable\"}\\n";
            return 11;
        }

        platform::windows::WindowsEndpointRegistry endpoint_registry;
        std::optional<device::RegistryValue> composite;
        const std::wstring composite_name = L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15";
        if (!endpoint_registry.ReadValue(endpoint_id, composite_name, &composite)) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"CompositeFxReadFailed\"}\\n";
            return 11;
        }
        bool binding_present = false;\n        unsigned int binding_count = 0;
        if (composite) {
            if (composite->kind != device::RegistryValueKind::MultiString) {
                std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"CompositeFxTypeMismatch\"}\\n";
                return 11;
            }
            for (const auto& item : composite->multi_string_value) {
                if (_wcsicmp(item.c_str(), L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}") == 0)
                    binding_present = true;\n                    ++binding_count;
            }
        }
        if (!binding_present) {
            std::wcout << L"{\"status\":\"NotApplied\",\"detail\":\"EndpointBindingAbsent\"}\\n";
            return 10;
        }
        if (binding_count != 1) {\n            std::wcout << L"{\\\"status\\\":\\\"Inconsistent\\\",\\\"detail\\\":\\\"DuplicateEndpointBinding\\\"}\\n";\n            return 11;\n        }\n        const DWORD dll_attributes = GetFileAttributesW(dll_path.c_str());
        if (dll_attributes == INVALID_FILE_ATTRIBUTES ||
            (dll_attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"ExpectedDllMissing\"}\\n";
            return 11;
        }
        platform::windows::WindowsApoRegistration registration;
        bool registered = false;
        const auto registration_result = registration.IsRegisteredFor(dll_path, &registered);
        if (registration_result != platform::windows::ApoRegistrationResult::Success || !registered) {
            std::wcout << L"{\"status\":\"Inconsistent\",\"detail\":\"ComOrApoMetadataMismatch\"}\\n";
            return 11;
        }
        std::wcout << L"{\"status\":\"Verified\",\"detail\":\"EndpointComApoAndDllMatch\"}\\n";
        return 0;
    }

    if (!IsElevated()) {
        std::wcerr << L"MicBridgeClean requires an elevated administrator token.\n";
        return kExitNotElevated;
    }

    ComApartment apartment;
    if (FAILED(apartment.Result())) {
        std::wcerr << L"COM initialization failed: 0x" << std::hex
                   << static_cast<unsigned long>(apartment.Result()) << L"\n";
        return kExitComInitialization;
    }

    std::wstring executable_directory, state_directory;
    if (!GetExecutableDirectory(&executable_directory) ||
        !GetStateDirectory(&state_directory)) {
        std::wcerr << L"Could not resolve the application or LocalAppData state directory.\n";
        return kExitRuntime;
    }

    const std::wstring dll_path = executable_directory + L"\\MicBridgeAPO.dll";
    const DWORD dll_attributes = GetFileAttributesW(dll_path.c_str());
    if (dll_attributes == INVALID_FILE_ATTRIBUTES ||
        (dll_attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
        std::wcerr << L"MicBridgeAPO.dll was not found beside MicBridgeClean.exe.\n";
        return kExitRuntime;
    }

    WindowsRegistrationAdapter registration;
    WindowsBindingAdapter binding(state_directory);
    app::ApoCommandService commands(registration, binding);

    const app::ApoCommandResult result = operation == L"attach"
        ? commands.Attach(endpoint_id, dll_path)
        : commands.Detach(endpoint_id);

    if (result == app::ApoCommandResult::Success) {
        std::wcout << (operation == L"attach"
            ? L"MicBridge APO registered and attached to the selected endpoint.\n"
            : L"MicBridge APO detached from the selected endpoint; global COM registration retained.\n");
    } else {
        std::wcerr << L"MicBridge operation failed (code "
                   << static_cast<int>(result) << L").\n";
    }
    return ExitFor(result);
}
