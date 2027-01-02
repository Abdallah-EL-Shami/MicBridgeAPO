#include "device/endpoint_recovery_executor.h"
#include "device/endpoint_baseline_restorer.h"
#ifdef _WIN32
#include "diagnostics/diagnostic_log.h"
#include <cstdio>
#endif

namespace micbridge::device {
#ifdef _WIN32
namespace {
void WriteRecoveryFinalizationTrace(const wchar_t* stage,
                                    const wchar_t* outcome,
                                    const std::wstring& detail) {
    micbridge::diagnostics::WriteDiagnosticLog(
        L"Recovery", stage, outcome, detail);
#if defined(MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
    // CTest captures stderr; mirror this narrow trace there in test-enabled
    // builds so a failing recovery boundary is visible in Actions output.
    std::fprintf(stderr, "[RecoveryTrace] stage=%ls outcome=%ls detail=%ls\n",
                 stage, outcome, detail.c_str());
    std::fflush(stderr);
#endif
}
} // namespace
#endif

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

        // Ordinary restoration does not need the reconstruction image.
        // Only build it for the exceptional case where the original FxProperties
        // key existed and is now missing.
        if (!baseline->fx_key_existed) {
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

        EndpointBaselineRestoreImage image;
        if (!BuildEndpointBaselineRestoreImage(*baseline, &image))
            return BindingResult::BaselineFailure;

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
#ifdef _WIN32
        const std::wstring context = L"endpoint=" + endpoint_id_ +
            L" operation=" + intent.operation_id +
            L" kind=" + std::to_wstring(static_cast<unsigned>(intent.kind)) +
            L" stage=" + std::to_wstring(static_cast<unsigned>(intent.stage));
#endif
        if (plan.durable_stage != EndpointOperationStage::BaselineKeyRestored ||
            !journal_) {
#ifdef _WIN32
            WriteRecoveryFinalizationTrace( L"Finalize.Preconditions", L"FAIL",
                context + L" plan_stage=" +
                std::to_wstring(static_cast<unsigned>(plan.durable_stage)) +
                L" journal_present=" + (journal_ ? L"1" : L"0"));
#endif
            return BindingResult::BaselineFailure;
        }
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.Preconditions", L"PASS", context);
#endif
        std::optional<EndpointBaseline> baseline;
        if (!baselines_.Load(endpoint_id_, &baseline) || !baseline) {
#ifdef _WIN32
            WriteRecoveryFinalizationTrace( L"Finalize.BaselineLoad", L"FAIL", context);
#endif
            return BindingResult::BaselineFailure;
        }
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.BaselineLoad", L"PASS", context);
#endif
        EndpointBaselineRestoreImage image;
        if (!BuildEndpointBaselineRestoreImage(*baseline, &image)) {
#ifdef _WIN32
            WriteRecoveryFinalizationTrace( L"Finalize.BuildRestoreImage", L"FAIL", context);
#endif
            return BindingResult::BaselineFailure;
        }
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.BuildRestoreImage", L"PASS", context);
#endif
        std::unique_ptr<IEndpointTemporaryKeyLease> lease;
        if (!registry_.OpenValidatedBaselineTemporaryKey(
                endpoint_id_, image, intent, &lease) || !lease) {
#ifdef _WIN32
            WriteRecoveryFinalizationTrace( L"Finalize.OpenValidatedLease", L"FAIL", context);
#endif
            return BindingResult::RegistryFailure;
        }
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.OpenValidatedLease", L"PASS", context);
#endif
        if (!lease->PopulateAndValidate(image)) {
#ifdef _WIN32
            WriteRecoveryFinalizationTrace( L"Finalize.ValidatePublishedImage", L"FAIL", context);
#endif
            return BindingResult::RegistryFailure;
        }
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.ValidatePublishedImage", L"PASS", context);
        WriteRecoveryFinalizationTrace( L"Finalize.JournalComplete", L"ENTER", context);
#endif
        // Complete first. If marker cleanup then fails or the process stops,
        // the no-pending path performs independently validated orphan cleanup.
        if (!journal_->Complete(endpoint_id_, intent.operation_id,
                                intent.kind, EndpointOperationStage::BaselineKeyRestored)) {
#ifdef _WIN32
            WriteRecoveryFinalizationTrace( L"Finalize.JournalComplete", L"FAIL", context);
#endif
            return BindingResult::BaselineFailure;
        }
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.JournalComplete", L"SUCCESS", context);
#endif
        const bool marker_removed =
            registry_.RemovePublishedBaselineOwnershipMarker(endpoint_id_, image, intent);
#ifdef _WIN32
        WriteRecoveryFinalizationTrace( L"Finalize.MarkerCleanup",
            marker_removed ? L"SUCCESS" : L"FAIL", context);
#endif
        return marker_removed ? BindingResult::Success : BindingResult::RegistryFailure;
    }

    default:
        return BindingResult::BaselineFailure;
    }
}

} // namespace micbridge::device
