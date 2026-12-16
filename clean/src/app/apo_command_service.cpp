#include "app/apo_command_service.h"

namespace micbridge::app {

ApoCommandService::ApoCommandService(IApoRegistration& registration,
                                     IEndpointBinding& binding) noexcept
    : registration_(registration), binding_(binding) {}

ApoCommandResult ApoCommandService::Attach(
    const std::wstring& endpoint_id, const std::wstring& dll_path) {
    if (endpoint_id.empty() || dll_path.empty())
        return ApoCommandResult::InvalidArgument;

    bool already_registered = false;
    const auto query = registration_.IsRegisteredFor(dll_path, &already_registered);
    if (query != RegistrationOperationResult::Success)
        return ApoCommandResult::RegistrationFailure;

    const bool registered_here = !already_registered;
    if (registered_here &&
        registration_.Register(dll_path) != RegistrationOperationResult::Success)
        return ApoCommandResult::RegistrationFailure;

    const auto binding_result = binding_.Attach(endpoint_id);
    if (binding_result == device::BindingResult::Success)
        return ApoCommandResult::Success;

    // If this invocation created the machine-wide registration, undo only that
    // registration. A pre-existing matching registration belongs to the
    // existing installation and must remain available to other endpoints.
    if (registered_here &&
        registration_.UnregisterIfMatches(dll_path) !=
            RegistrationOperationResult::Success)
        return ApoCommandResult::RollbackFailure;

    return ApoCommandResult::BindingFailure;
}

ApoCommandResult ApoCommandService::Detach(const std::wstring& endpoint_id) {
    if (endpoint_id.empty()) return ApoCommandResult::InvalidArgument;
    return binding_.Detach(endpoint_id) == device::BindingResult::Success
        ? ApoCommandResult::Success
        : ApoCommandResult::BindingFailure;
}

} // namespace micbridge::app
