#pragma once

#include "device/endpoint_binding_manager.h"

namespace micbridge::device {

// Owns baseline restoration for explicit Detach and pending-operation recovery.
// It consumes an existing intent when recovering and never manufactures a new
// identity for that operation.
class EndpointBaselineRestorer final {
public:
    EndpointBaselineRestorer(IEndpointRegistry& registry,
                             IEndpointBaselineStore& baselines,
                             IEndpointOperationJournal* journal) noexcept;

    BindingResult Restore(
        const std::wstring& endpoint_id,
        const EndpointOperationIntent* original_intent = nullptr);

private:
    IEndpointRegistry& registry_;
    IEndpointBaselineStore& baselines_;
    IEndpointOperationJournal* journal_;
};

} // namespace micbridge::device
