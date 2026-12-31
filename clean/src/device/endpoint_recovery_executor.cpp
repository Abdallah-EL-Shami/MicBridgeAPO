#include "device/endpoint_recovery_executor.h"
#include "device/endpoint_baseline_restorer.h"

namespace micbridge::device {

EndpointRecoveryExecutor::EndpointRecoveryExecutor(
    IEndpointRegistry& registry, IEndpointBaselineStore& baselines,
    IEndpointOperationJournal* journal,
    const std::wstring& endpoint_id) noexcept
    : registry_(registry), baselines_(baselines), journal_(journal),
      endpoint_id_(endpoint_id) {}

BindingResult EndpointRecoveryExecutor::Execute(
    const EndpointOperationIntent& intent, const RecoveryPlan& plan) {
    if (intent.endpoint_id != endpoint_id_ ||
        intent.kind != plan.original_kind ||
        intent.stage != plan.durable_stage)
        return BindingResult::BaselineFailure;

    switch (plan.action) {
    case RecoveryAction::RestoreBaseline: {
        // IntentPersisted is durable before the first Registry mutation for
        // both operation kinds. It is the only action implemented by the
        // current restorer boundary at this point.
        if (plan.durable_stage != EndpointOperationStage::IntentPersisted)
            return BindingResult::BaselineFailure;
        EndpointBaselineRestorer restorer(registry_, baselines_, journal_);
        return restorer.Restore(endpoint_id_, &intent);
    }

    case RecoveryAction::ResumeTemporaryKeyConstruction:
    case RecoveryAction::PublishValidatedTemporaryKey:
    case RecoveryAction::FinishPublishedBaselineRestore:
    case RecoveryAction::FinalizeJournalThenCleanupMarker:
    default:
        // Later stages require temporary-key/marker-specific primitives.
        // Never route them through the generic baseline restore path.
        return BindingResult::BaselineFailure;
    }
}

} // namespace micbridge::device
