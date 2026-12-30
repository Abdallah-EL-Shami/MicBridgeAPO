#include "app/apo_command_service.h"
#ifdef _WIN32
#include "diagnostics/diagnostic_log.h"
#endif

namespace micbridge::app {

StartupRecoveryService::StartupRecoveryService(
    IStartupRecoveryJournal& journal, IEndpointBinding& binding) noexcept
    : journal_(journal), binding_(binding) {}

bool StartupRecoveryService::RecoverPendingOperations() {
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.Begin", L"ENTER",
        L"loading durable endpoint operation records");
#endif
    std::vector<std::wstring> pending;
    if (!journal_.LoadPending(&pending)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.LoadJournal", L"FAIL",
            L"journal enumeration or validation failed; new mutations must remain blocked");
#endif
        return false;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.LoadJournal",
        pending.empty() ? L"EMPTY" : L"PENDING",
        L"pending_count=" + std::to_wstring(pending.size()));
#endif
    for (size_t index = 0; index < pending.size(); ++index) {
        const auto& endpoint_id = pending[index];
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Endpoint.Begin", L"ENTER",
            L"index=" + std::to_wstring(index + 1) + L" total=" +
            std::to_wstring(pending.size()) + L" endpoint=" + endpoint_id +
            L" action=retry_idempotent_detach");
#endif
        const device::BindingResult result = binding_.Detach(endpoint_id);
        if (result != device::BindingResult::Success) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"Recovery", L"Endpoint.Detach", L"FAIL",
                L"endpoint=" + endpoint_id + L" binding_result=" +
                std::to_wstring(static_cast<int>(result)) +
                L" action=retain_journal_block_new_mutations");
#endif
            return false;
        }
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Recovery", L"Endpoint.Detach", L"SUCCESS",
            L"endpoint=" + endpoint_id + L" journal_completion=confirmed");
#endif
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Recovery", L"Startup.Complete", L"SUCCESS",
        L"recovered_count=" + std::to_wstring(pending.size()));
#endif
    return true;
}

ApoCommandService::ApoCommandService(IApoRegistration& registration,
                                     IEndpointBinding& binding) noexcept
    : registration_(registration), binding_(binding) {}

ApoCommandResult ApoCommandService::Attach(
    const std::wstring& endpoint_id, const std::wstring& dll_path) {
    if (endpoint_id.empty() || dll_path.empty()) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Command", L"Attach.Validate", L"BLOCKED", L"Endpoint ID or DLL path is empty.");
#endif
        return ApoCommandResult::InvalidArgument;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Command", L"Attach.Start", L"ENTER", L"Starting endpoint attach and shared COM registration check.");
#endif

    bool already_registered = false;
    const auto query = registration_.IsRegisteredFor(dll_path, &already_registered);
    if (query != RegistrationOperationResult::Success) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"COM", L"Attach.RegistrationQuery", L"FAIL", L"Could not inspect current COM registration.");
#endif
        return ApoCommandResult::RegistrationFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"COM", L"Attach.RegistrationQuery", already_registered ? L"EXISTING" : L"MISSING", dll_path);
#endif

    const bool registered_here = !already_registered;
    if (registered_here) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"COM", L"Attach.Register", L"START", dll_path);
#endif
        const auto register_result = registration_.Register(dll_path);
        if (register_result != RegistrationOperationResult::Success) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"COM", L"Attach.Register", L"FAIL", dll_path);
#endif
            // Register() performs its own immediate rollback. If that rollback
            // failed, retry through the same CLSID-scoped baseline restoration
            // path. A conflicting server is never touched.
            if (register_result != RegistrationOperationResult::Conflict) {
                const auto recovery = registration_.UnregisterIfMatches(dll_path);
#ifdef _WIN32
                diagnostics::WriteDiagnosticLog(L"COM", L"Attach.RegisterRecovery",
                    recovery == RegistrationOperationResult::Success ? L"SUCCESS" : L"FAIL",
                    dll_path);
#endif
                if (recovery != RegistrationOperationResult::Success)
                    return ApoCommandResult::RollbackFailure;
            }
            return ApoCommandResult::RegistrationFailure;
        }
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"COM", L"Attach.Register", L"SUCCESS", dll_path);
#endif
    }

    const auto binding_result = binding_.Attach(endpoint_id);
    if (binding_result == device::BindingResult::Success) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Endpoint", L"Attach.Binding", L"SUCCESS", endpoint_id);
        diagnostics::WriteDiagnosticLog(L"Command", L"Attach.Complete", L"SUCCESS", endpoint_id);
#endif
        return ApoCommandResult::Success;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Attach.Binding", L"FAIL", endpoint_id + L" result=" + std::to_wstring(static_cast<int>(binding_result)));
#endif

    // If this invocation created the machine-wide registration, undo only that
    // registration. A pre-existing matching registration belongs to the
    // existing installation and must remain available to other endpoints.
    if (registered_here) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"COM", L"Attach.RollbackRegistration", L"START", dll_path);
#endif
        if (registration_.UnregisterIfMatches(dll_path) != RegistrationOperationResult::Success) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"COM", L"Attach.RollbackRegistration", L"FAIL", dll_path);
#endif
            return ApoCommandResult::RollbackFailure;
        }
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"COM", L"Attach.RollbackRegistration", L"SUCCESS", dll_path);
#endif
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Command", L"Attach.Complete", L"FAIL", endpoint_id);
#endif
    return ApoCommandResult::BindingFailure;
}

ApoCommandResult ApoCommandService::Detach(const std::wstring& endpoint_id) {
    if (endpoint_id.empty()) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Command", L"Detach.Validate", L"BLOCKED", L"Endpoint ID is empty.");
#endif
        return ApoCommandResult::InvalidArgument;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Command", L"Detach.Start", L"ENTER", endpoint_id);
#endif
    const auto result = binding_.Detach(endpoint_id);
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Detach.Binding", result == device::BindingResult::Success ? L"SUCCESS" : L"FAIL", endpoint_id + L" result=" + std::to_wstring(static_cast<int>(result)));
    diagnostics::WriteDiagnosticLog(L"Command", L"Detach.Complete", result == device::BindingResult::Success ? L"SUCCESS" : L"FAIL", endpoint_id);
#endif
    return result == device::BindingResult::Success
        ? ApoCommandResult::Success : ApoCommandResult::BindingFailure;
}

ApoCommandResult ApoCommandService::Uninstall(
    const std::wstring& dll_path, IEndpointBindingInventory& inventory) {
    if (dll_path.empty()) return ApoCommandResult::InvalidArgument;
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Command", L"Uninstall.Start", L"ENTER",
        L"Scanning capture endpoints for the MicBridge CLSID only.");
#endif
    std::vector<std::wstring> endpoints;
    if (!inventory.FindMicBridgeEndpoints(&endpoints)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Uninstall", L"Inventory.Scan", L"FAIL",
            L"Endpoint inventory was incomplete; COM registration was retained.");
#endif
        return ApoCommandResult::BindingFailure;
    }
    for (const auto& endpoint_id : endpoints) {
        const auto result = binding_.Detach(endpoint_id);
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Uninstall", L"Endpoint.Detach",
            result == device::BindingResult::Success ? L"SUCCESS" : L"FAIL",
            endpoint_id + L" result=" + std::to_wstring(static_cast<int>(result)));
#endif
        if (result != device::BindingResult::Success)
            return ApoCommandResult::BindingFailure;
    }
    std::vector<std::wstring> remaining;
    if (!inventory.FindMicBridgeEndpoints(&remaining) || !remaining.empty()) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Uninstall", L"Inventory.Verify", L"FAIL",
            L"MicBridge endpoint references remain or could not be verified.");
#endif
        return ApoCommandResult::BindingFailure;
    }
    const auto restore = registration_.UnregisterIfMatches(dll_path);
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"COM", L"Uninstall.RestoreBaseline",
        restore == RegistrationOperationResult::Success ? L"SUCCESS" : L"FAIL",
        dll_path);
#endif
    if (restore != RegistrationOperationResult::Success)
        return ApoCommandResult::RegistrationFailure;
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Command", L"Uninstall.Complete", L"SUCCESS",
        L"MicBridge references are absent and CLSID-scoped COM baseline restored; app files and state retained.");
#endif
    return ApoCommandResult::Success;
}

} // namespace micbridge::app
