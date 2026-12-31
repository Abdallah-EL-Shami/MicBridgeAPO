#pragma once

#include "device/endpoint_binding_manager.h"
#include "device/endpoint_recovery_plan.h"

namespace micbridge::device {

// Executes the action selected by the pure recovery planner. The coordinator
// remains responsible for inventory validation and selecting the original
// durable intent; this class never creates or replaces an operation identity.
class EndpointRecoveryExecutor final {
public:
    EndpointRecoveryExecutor(IEndpointRegistry& registry,
                             IEndpointBaselineStore& baselines,
                             IEndpointOperationJournal* journal,
                             const std::wstring& endpoint_id) noexcept;

    BindingResult Execute(const EndpointOperationIntent& intent,
                          const RecoveryPlan& plan);

private:
    IEndpointRegistry& registry_;
    IEndpointBaselineStore& baselines_;
    IEndpointOperationJournal* journal_;
    std::wstring endpoint_id_;
};

} // namespace micbridge::device
