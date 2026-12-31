#include "device/endpoint_recovery_plan.h"

namespace micbridge::device {
namespace {

bool IsCanonicalGuid(const std::wstring& value) noexcept {
    if (value.size() != 38 || value.front() != L'{' || value.back() != L'}')
        return false;
    for (size_t i = 1; i + 1 < value.size(); ++i) {
        if (i == 9 || i == 14 || i == 19 || i == 24) {
            if (value[i] != L'-') return false;
            continue;
        }
        const wchar_t c = value[i];
        const bool hex = (c >= L'0' && c <= L'9') ||
                         (c >= L'a' && c <= L'f') ||
                         (c >= L'A' && c <= L'F');
        if (!hex) return false;
    }
    return true;
}

} // namespace

bool BuildRecoveryPlan(const EndpointOperationIntent& intent,
                       RecoveryPlan* plan) noexcept {
    if (!plan || intent.endpoint_id.empty() ||
        !IsCanonicalGuid(intent.operation_id) ||
        intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id)
        return false;

    RecoveryPlan candidate;
    candidate.original_kind = intent.kind;
    candidate.durable_stage = intent.stage;

    switch (intent.kind) {
    case EndpointOperationKind::Attach:
        candidate.disposition = RecoveryDisposition::AttachRollback;
        break;
    case EndpointOperationKind::Detach:
        candidate.disposition = RecoveryDisposition::DetachCompletion;
        break;
    case EndpointOperationKind::Unspecified:
    default:
        return false;
    }

    switch (intent.stage) {
    case EndpointOperationStage::IntentPersisted:
        candidate.action = RecoveryAction::RestoreBaseline;
        break;
    case EndpointOperationStage::TemporaryKeyCreated:
        candidate.action = RecoveryAction::ResumeTemporaryKeyConstruction;
        break;
    case EndpointOperationStage::TemporaryKeyValidated:
        candidate.action = RecoveryAction::PublishValidatedTemporaryKey;
        break;
    case EndpointOperationStage::TemporaryKeyPublished:
        candidate.action = RecoveryAction::FinishPublishedBaselineRestore;
        break;
    case EndpointOperationStage::BaselineKeyRestored:
        candidate.action = RecoveryAction::FinalizeJournalThenCleanupMarker;
        break;
    default:
        return false;
    }

    *plan = candidate;
    return true;
}

} // namespace micbridge::device
