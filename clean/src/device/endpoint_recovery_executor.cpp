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

    const auto populate_and_advance = [&](const EndpointOperationIntent& current,
                                          const EndpointBaselineRestoreImage& image) {
        if (!journal_ ||
            current.stage != EndpointOperationStage::TemporaryKeyCreated)
            return BindingResult::BaselineFailure;

        std::unique_ptr<IEndpointTemporaryKeyLease> lease;
        if (!registry_.OpenValidatedBaselineTemporaryKey(
                endpoint_id_, image, current, &lease) || !lease)
            return BindingResult::RegistryFailure;

        if (!lease->PopulateAndValidate(image))
            return BindingResult::RegistryFailure;

        if (!journal_->UpdateStage(
                endpoint_id_, current.operation_id,
                EndpointOperationStage::TemporaryKeyCreated,
                EndpointOperationStage::TemporaryKeyValidated))
            return BindingResult::BaselineFailure;
        return BindingResult::Success;
    };

    switch (plan.action) {
    case RecoveryAction::RestoreBaseline: {
        if (plan.durable_stage != EndpointOperationStage::IntentPersisted)
            return BindingResult::BaselineFailure;

        std::optional<EndpointBaseline> baseline;
        if (!baselines_.Load(endpoint_id_, &baseline) || !baseline)
            return BindingResult::BaselineFailure;

        EndpointBaselineRestoreImage image;
        if (!BuildEndpointBaselineRestoreImage(*baseline, &image))
            return BindingResult::BaselineFailure;

        // A temporary replacement is needed only when the immutable baseline
        // says FxProperties existed but the live key is now absent. If the
        // original key is still present, or it was originally absent, retain
        // the established value/security-aware baseline restorer path.
        if (!image.fx_key_existed) {
            EndpointBaselineRestorer restorer(registry_, baselines_, journal_);
            return restorer.Restore(endpoint_id_, &intent);
        }

        bool live_fx_exists = false;
        if (!registry_.FxKeyExists(endpoint_id_, &live_fx_exists))
            return BindingResult::RegistryFailure;
        if (live_fx_exists) {
            EndpointBaselineRestorer restorer(registry_, baselines_, journal_);
            return restorer.Restore(endpoint_id_, &intent);
        }

        if (!journal_ ||
            !registry_.CreateBaselineTemporaryKey(endpoint_id_, image, intent))
            return BindingResult::RegistryFailure;

        if (!journal_->UpdateStage(
                endpoint_id_, intent.operation_id,
                EndpointOperationStage::IntentPersisted,
                EndpointOperationStage::TemporaryKeyCreated))
            return BindingResult::BaselineFailure;

        EndpointOperationIntent created_intent = intent;
        created_intent.stage = EndpointOperationStage::TemporaryKeyCreated;
        return populate_and_advance(created_intent, image);
    }

    case RecoveryAction::ResumeTemporaryKeyConstruction: {
        if (plan.durable_stage != EndpointOperationStage::TemporaryKeyCreated)
            return BindingResult::BaselineFailure;
        std::optional<EndpointBaseline> baseline;
        EndpointBaselineRestoreImage image;
        if (!baselines_.Load(endpoint_id_, &baseline) || !baseline ||
            !BuildEndpointBaselineRestoreImage(*baseline, &image))
            return BindingResult::BaselineFailure;
        return populate_and_advance(intent, image);
    }

    case RecoveryAction::PublishValidatedTemporaryKey: {
        if (plan.durable_stage != EndpointOperationStage::TemporaryKeyValidated ||
            !journal_)
            return BindingResult::BaselineFailure;
        std::optional<EndpointBaseline> baseline;
        EndpointBaselineRestoreImage image;
        if (!baselines_.Load(endpoint_id_, &baseline) || !baseline ||
            !BuildEndpointBaselineRestoreImage(*baseline, &image))
            return BindingResult::BaselineFailure;

        std::unique_ptr<IEndpointTemporaryKeyLease> lease;
        if (!registry_.OpenValidatedBaselineTemporaryKey(
                endpoint_id_, image, intent, &lease) || !lease)
            return BindingResult::RegistryFailure;
        // On a restart after rename this operation is read-only validation;
        // on an unpublished temporary key it re-verifies the minimal image.
        if (!lease->PopulateAndValidate(image) ||
            !lease->PublishToBaselineKey())
            return BindingResult::RegistryFailure;

        return journal_->UpdateStage(
            endpoint_id_, intent.operation_id,
            EndpointOperationStage::TemporaryKeyValidated,
            EndpointOperationStage::TemporaryKeyPublished)
            ? BindingResult::Success : BindingResult::BaselineFailure;
    }

    case RecoveryAction::FinishPublishedBaselineRestore: {
        if (plan.durable_stage != EndpointOperationStage::TemporaryKeyPublished ||
            !journal_)
            return BindingResult::BaselineFailure;
        std::optional<EndpointBaseline> baseline;
        EndpointBaselineRestoreImage image;
        if (!baselines_.Load(endpoint_id_, &baseline) || !baseline ||
            !BuildEndpointBaselineRestoreImage(*baseline, &image))
            return BindingResult::BaselineFailure;
        std::unique_ptr<IEndpointTemporaryKeyLease> lease;
        if (!registry_.OpenValidatedBaselineTemporaryKey(
                endpoint_id_, image, intent, &lease) || !lease)
            return BindingResult::RegistryFailure;
        // Published leases are strictly read-only and verify only the
        // original Class, managed values and original security descriptor.
        if (!lease->PopulateAndValidate(image))
            return BindingResult::RegistryFailure;
        return journal_->UpdateStage(
            endpoint_id_, intent.operation_id,
            EndpointOperationStage::TemporaryKeyPublished,
            EndpointOperationStage::BaselineKeyRestored)
            ? BindingResult::Success : BindingResult::BaselineFailure;
    }

    case RecoveryAction::FinalizeJournalThenCleanupMarker: {
        if (plan.durable_stage != EndpointOperationStage::BaselineKeyRestored ||
            !journal_)
            return BindingResult::BaselineFailure;
        std::optional<EndpointBaseline> baseline;
        EndpointBaselineRestoreImage image;
        if (!baselines_.Load(endpoint_id_, &baseline) || !baseline ||
            !BuildEndpointBaselineRestoreImage(*baseline, &image))
            return BindingResult::BaselineFailure;
        std::unique_ptr<IEndpointTemporaryKeyLease> lease;
        if (!registry_.OpenValidatedBaselineTemporaryKey(
                endpoint_id_, image, intent, &lease) || !lease)
            return BindingResult::RegistryFailure;
        if (!lease->PopulateAndValidate(image))
            return BindingResult::RegistryFailure;

        // Complete first. If marker cleanup then fails or the process stops,
        // the no-pending path performs independently validated orphan cleanup.
        if (!journal_->Complete(endpoint_id_, intent.operation_id,
                                intent.kind, EndpointOperationStage::BaselineKeyRestored))
            return BindingResult::BaselineFailure;
        return registry_.RemovePublishedBaselineOwnershipMarker(
                   endpoint_id_, image, intent)
            ? BindingResult::Success : BindingResult::RegistryFailure;
    }

    default:
        return BindingResult::BaselineFailure;
    }
}

} // namespace micbridge::device
