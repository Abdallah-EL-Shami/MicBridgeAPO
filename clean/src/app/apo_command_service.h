#pragma once

#include "device/endpoint_binding_manager.h"

#include <string>
#include <vector>

namespace micbridge::app {

enum class RegistrationOperationResult {
    Success,
    Conflict,
    Failure
};

class IApoRegistration {
public:
    virtual ~IApoRegistration() = default;
    virtual RegistrationOperationResult IsRegisteredFor(
        const std::wstring& dll_path, bool* registered) = 0;
    virtual RegistrationOperationResult Register(
        const std::wstring& dll_path) = 0;
    virtual RegistrationOperationResult UnregisterIfMatches(
        const std::wstring& dll_path) = 0;
};

class IEndpointBinding {
public:
    virtual ~IEndpointBinding() = default;
    // Complete the validated Journal inventory once before CLI mutations.
    virtual bool RecoverPendingOperations() = 0;
    virtual device::BindingResult Attach(const std::wstring& endpoint_id) = 0;
    virtual device::BindingResult Detach(const std::wstring& endpoint_id) = 0;
};

// Startup recovery is a single orchestration call into the endpoint recovery
// gate. It must not translate durable intents into endpoint IDs and call Detach.
class StartupRecoveryService final {
public:
    explicit StartupRecoveryService(IEndpointBinding& binding) noexcept;
    bool RecoverPendingOperations();
private:
    IEndpointBinding& binding_;
};

class IEndpointBindingInventory {
public:
    virtual ~IEndpointBindingInventory() = default;
    virtual bool FindMicBridgeEndpoints(std::vector<std::wstring>* endpoint_ids) = 0;
};

enum class ApoCommandResult {
    Success,
    InvalidArgument,
    RegistrationFailure,
    BindingFailure,
    RollbackFailure
};

// Coordinates the two independently tested Windows operations. Device detach
// deliberately does not unregister the machine-wide COM/APO class.
class ApoCommandService final {
public:
    ApoCommandService(IApoRegistration& registration,
                      IEndpointBinding& binding) noexcept;

    ApoCommandResult Attach(const std::wstring& endpoint_id,
                            const std::wstring& dll_path);
    ApoCommandResult Detach(const std::wstring& endpoint_id);
    ApoCommandResult Uninstall(const std::wstring& dll_path,
                               IEndpointBindingInventory& inventory);

private:
    IApoRegistration& registration_;
    IEndpointBinding& binding_;
};

} // namespace micbridge::app
