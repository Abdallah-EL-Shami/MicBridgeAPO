#include "device/endpoint_recovery_plan.h"

#include <cstdio>
#include <string>

using namespace micbridge::device;

namespace {
int failures = 0;
#define CHECK(value) do { if (!(value)) { ++failures; std::printf("FAIL line %d: %s\\n", __LINE__, #value); } } while (0)

EndpointOperationIntent MakeIntent(EndpointOperationKind kind,
                                   EndpointOperationStage stage) {
    EndpointOperationIntent intent;
    intent.endpoint_id = L"{ENDPOINT}";
    intent.operation_id = L"{11111111-2222-3333-4444-555555555555}";
    intent.temporary_key_name = L"MBAPO-Txn-" + intent.operation_id;
    intent.kind = kind;
    intent.stage = stage;
    return intent;
}

void TestAllKindStagePairs() {
    const EndpointOperationStage stages[] = {
        EndpointOperationStage::IntentPersisted,
        EndpointOperationStage::TemporaryKeyCreated,
        EndpointOperationStage::TemporaryKeyValidated,
        EndpointOperationStage::TemporaryKeyPublished,
        EndpointOperationStage::BaselineKeyRestored
    };
    const RecoveryAction actions[] = {
        RecoveryAction::RestoreBaseline,
        RecoveryAction::ResumeTemporaryKeyConstruction,
        RecoveryAction::PublishValidatedTemporaryKey,
        RecoveryAction::FinishPublishedBaselineRestore,
        RecoveryAction::FinalizeJournalThenCleanupMarker
    };
    for (const auto kind : {EndpointOperationKind::Attach,
                            EndpointOperationKind::Detach}) {
        for (size_t i = 0; i < 5; ++i) {
            RecoveryPlan plan;
            const auto intent = MakeIntent(kind, stages[i]);
            CHECK(BuildRecoveryPlan(intent, &plan));
            CHECK(plan.original_kind == kind);
            CHECK(plan.durable_stage == stages[i]);
            CHECK(plan.action == actions[i]);
            CHECK(plan.disposition ==
                (kind == EndpointOperationKind::Attach
                    ? RecoveryDisposition::AttachRollback
                    : RecoveryDisposition::DetachCompletion));
        }
    }
}

void TestRejectsInvalidIntentWithoutChangingOutput() {
    RecoveryPlan output;
    output.action = RecoveryAction::FinalizeJournalThenCleanupMarker;
    const RecoveryPlan before = output;

    auto intent = MakeIntent(EndpointOperationKind::Attach,
                             EndpointOperationStage::IntentPersisted);
    intent.kind = EndpointOperationKind::Unspecified;
    CHECK(!BuildRecoveryPlan(intent, &output));
    CHECK(output.action == before.action);

    intent = MakeIntent(EndpointOperationKind::Attach,
                        EndpointOperationStage::IntentPersisted);
    intent.stage = static_cast<EndpointOperationStage>(99);
    CHECK(!BuildRecoveryPlan(intent, &output));

    intent = MakeIntent(EndpointOperationKind::Attach,
                        EndpointOperationStage::IntentPersisted);
    intent.operation_id = L"not-a-guid";
    CHECK(!BuildRecoveryPlan(intent, &output));

    intent = MakeIntent(EndpointOperationKind::Attach,
                        EndpointOperationStage::IntentPersisted);
    intent.temporary_key_name += L"-replacement";
    CHECK(!BuildRecoveryPlan(intent, &output));

    intent = MakeIntent(EndpointOperationKind::Attach,
                        EndpointOperationStage::IntentPersisted);
    intent.endpoint_id.clear();
    CHECK(!BuildRecoveryPlan(intent, &output));

    CHECK(!BuildRecoveryPlan(
        MakeIntent(EndpointOperationKind::Attach,
                   EndpointOperationStage::IntentPersisted), nullptr));
}
} // namespace

int main() {
    TestAllKindStagePairs();
    TestRejectsInvalidIntentWithoutChangingOutput();
    if (failures != 0) {
        std::printf("%d recovery planner test(s) failed.\\n", failures);
        return 1;
    }
    std::printf("All recovery planner tests passed.\\n");
    return 0;
}
