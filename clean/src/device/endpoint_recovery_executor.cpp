#include "device/endpoint_recovery_executor.h"

namespace micbridge::device {

// The baseline-restoration implementation remains in the binding manager
// translation unit during this structural extraction. It will move behind
// its own restorer boundary in the next P-05 step.
BindingResult RestoreEndpointToBaseline(
    IEndpointRegistry& registry, IEndpointBaselineStore& baselines,
    IEndpointOperationJournal* journal, const std::wstring& device_id,
    const EndpointOperationIntent* original_intent);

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
    case RecoveryAction::RestoreBaseline:
        // IntentPersisted is durable before the first Registry mutation for
        // both operation kinds. It is the only action implemented by the
        // current restorer boundary at this point.
        if (plan.durable_stage != EndpointOperationStage::IntentPersisted)
            return BindingResult::BaselineFailure;
        return RestoreEndpointToBaseline(
            registry_, baselines_, journal_, endpoint_id_, &intent);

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
