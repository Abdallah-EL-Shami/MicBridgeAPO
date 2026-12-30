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
    virtual device::BindingResult Attach(const std::wstring& endpoint_id) = 0;
    virtual device::BindingResult Detach(const std::wstring& endpoint_id) = 0;
};

// Enumerates only endpoints whose live CompositeFX chain contains the MicBridge CLSID.
// Implementations must fail closed if any endpoint or registry query cannot be inspected.
// Startup recovery uses the same endpoint-binding contract as normal detach,
// while journal enumeration remains independently injectable for orchestration tests.
class IStartupRecoveryJournal {
public:
    virtual ~IStartupRecoveryJournal() = default;
    virtual bool LoadPending(std::vector<std::wstring>* endpoint_ids) = 0;
};

class StartupRecoveryService final {
public:
    StartupRecoveryService(IStartupRecoveryJournal& journal,
                           IEndpointBinding& binding) noexcept;
    bool RecoverPendingOperations();
private:
    IStartupRecoveryJournal& journal_;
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
