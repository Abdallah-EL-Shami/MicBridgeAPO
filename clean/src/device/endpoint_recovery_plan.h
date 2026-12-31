#pragma once

#include "device/endpoint_binding_manager.h"

namespace micbridge::device {

enum class RecoveryAction {
    RestoreBaseline,
    ResumeTemporaryKeyConstruction,
    PublishValidatedTemporaryKey,
    FinishPublishedBaselineRestore,
    FinalizeJournalThenCleanupMarker
};

enum class RecoveryDisposition {
    AttachRollback,
    DetachCompletion
};

struct RecoveryPlan {
    EndpointOperationKind original_kind = EndpointOperationKind::Unspecified;
    EndpointOperationStage durable_stage = EndpointOperationStage::IntentPersisted;
    RecoveryAction action = RecoveryAction::RestoreBaseline;
    RecoveryDisposition disposition = RecoveryDisposition::AttachRollback;
};

// Pure validation and planning only. This function must not access Registry,
// Journal, filesystem, or mutate the supplied intent.
bool BuildRecoveryPlan(const EndpointOperationIntent& intent,
                       RecoveryPlan* plan) noexcept;

} // namespace micbridge::device
