#include "device/endpoint_binding_manager.h"
#include "device/endpoint_recovery_plan.h"
#include "device/endpoint_recovery_executor.h"
#include "device/endpoint_baseline_restorer.h"
#ifdef _WIN32
#include "diagnostics/diagnostic_log.h"
#endif

#include <algorithm>

namespace micbridge::device {
namespace {

bool EqualOrdinalIgnoreCase(const std::wstring& left,
                            const std::wstring& right) {
    if (left.size() != right.size()) return false;
    for (size_t i = 0; i < left.size(); ++i) {
        wchar_t a = left[i], b = right[i];
        if (a >= L'a' && a <= L'z') a = static_cast<wchar_t>(a - (L'a' - L'A'));
        if (b >= L'a' && b <= L'z') b = static_cast<wchar_t>(b - (L'a' - L'A'));
        if (a != b) return false;
    }
    return true;
}

bool ContainsClsid(const std::vector<std::wstring>& values) {
    return std::any_of(values.begin(), values.end(), [](const std::wstring& value) {
        return EqualOrdinalIgnoreCase(value, kMicBridgeClsid);
    });
}

std::vector<std::wstring> WithoutMicBridge(
    const std::vector<std::wstring>& values) {
    std::vector<std::wstring> result;
    result.reserve(values.size());
    for (const auto& value : values) {
        if (!EqualOrdinalIgnoreCase(value, kMicBridgeClsid)) result.push_back(value);
    }
    return result;
}



bool RegistryValuesEqual(const std::optional<RegistryValue>& left,
                         const std::optional<RegistryValue>& right) {
    if (left.has_value() != right.has_value()) return false;
    if (!left) return true;
    if (left->kind != right->kind) return false;
    if (left->native_type != right->native_type) return false;
    if (left->kind == RegistryValueKind::String)
        return left->raw_data == right->raw_data &&
               left->string_value == right->string_value;
    if (left->kind == RegistryValueKind::MultiString)
        // CompositeFX is conflict-aware: vendor entries may be added or
        // MicBridge removed, so its serialized bytes necessarily change.
        // Compare the native type and decoded entries, not stale source bytes.
        return left->multi_string_value == right->multi_string_value;
    return left->raw_data == right->raw_data;
}

bool IsMicBridgeOwnedRootValue(const std::wstring& name) {
    return EqualOrdinalIgnoreCase(name, kFxAssociationValue) ||
           EqualOrdinalIgnoreCase(name, kCompositeFxValue);
}

const RegistryKeyTreeSnapshot* FindTreeNode(
    const EndpointRegistryTreeSnapshot& tree, const std::wstring& path) {
    const auto found = std::find_if(tree.fx_properties_keys.begin(),
        tree.fx_properties_keys.end(), [&](const RegistryKeyTreeSnapshot& node) {
            return EqualOrdinalIgnoreCase(node.relative_path, path);
        });
    return found == tree.fx_properties_keys.end() ? nullptr : &*found;
}

bool SameUnownedTreeValues(const EndpointRegistryTreeSnapshot& before,
                           const EndpointRegistryTreeSnapshot& after) {
    if (!before.captured || !after.captured) return false;

    // The root FxProperties key may legitimately disappear when it did not
    // exist in the immutable baseline and MicBridge created it for Attach.
    // Its two known MicBridge-owned values are excluded; every other root
    // value and every value below the root must remain byte/type identical.
    for (const auto& before_node : before.fx_properties_keys) {
        const auto* after_node = FindTreeNode(after, before_node.relative_path);
        if (!after_node) {
            if (before_node.relative_path.empty()) {
                const bool has_unowned_values = std::any_of(
                    before_node.values.begin(), before_node.values.end(),
                    [](const NamedRegistryValue& item) {
                        return !IsMicBridgeOwnedRootValue(item.name);
                    });
                if (!has_unowned_values) continue;
            }
            return false;
        }
        if (!before_node.exists || !after_node->exists ||
            !before_node.values_captured || !after_node->values_captured ||
            before_node.class_name != after_node->class_name)
            return false;

        for (const auto& before_value : before_node.values) {
            if (before_node.relative_path.empty() &&
                IsMicBridgeOwnedRootValue(before_value.name))
                continue;
            const auto found = std::find_if(after_node->values.begin(),
                after_node->values.end(), [&](const NamedRegistryValue& item) {
                    return EqualOrdinalIgnoreCase(item.name, before_value.name);
                });
            if (found == after_node->values.end() ||
                !RegistryValuesEqual(std::optional<RegistryValue>(found->value),
                                     std::optional<RegistryValue>(before_value.value)))
                return false;
        }

        const size_t before_unowned_count = static_cast<size_t>(std::count_if(
            before_node.values.begin(), before_node.values.end(),
            [&](const NamedRegistryValue& item) {
                return !(before_node.relative_path.empty() &&
                         IsMicBridgeOwnedRootValue(item.name));
            }));
        const size_t after_unowned_count = static_cast<size_t>(std::count_if(
            after_node->values.begin(), after_node->values.end(),
            [&](const NamedRegistryValue& item) {
                return !(before_node.relative_path.empty() &&
                         IsMicBridgeOwnedRootValue(item.name));
            }));
        if (before_unowned_count != after_unowned_count) return false;
    }

    for (const auto& after_node : after.fx_properties_keys) {
        if (!FindTreeNode(before, after_node.relative_path)) {
            // A newly-created FxProperties root is permitted only when it
            // contains no unowned values; descendants are never app-created
            // by the current Attach contract and therefore remain external.
            if (!after_node.relative_path.empty()) return false;
            if (std::any_of(after_node.values.begin(), after_node.values.end(),
                [](const NamedRegistryValue& item) {
                    return !IsMicBridgeOwnedRootValue(item.name);
                })) return false;
        }
    }
    return true;
}

bool CaptureFxTree(
    IEndpointRegistry& registry, const std::wstring& device_id,
    EndpointRegistryTreeSnapshot* snapshot) {
    return snapshot && registry.CaptureFxRegistryTree(device_id, snapshot) &&
           snapshot->captured;
}

bool VerifyUnownedFxValuesUnchanged(
    IEndpointRegistry& registry, const std::wstring& device_id,
    const EndpointRegistryTreeSnapshot& before_detach) {
    EndpointRegistryTreeSnapshot after_detach;
    return CaptureFxTree(registry, device_id, &after_detach) &&
           SameUnownedTreeValues(before_detach, after_detach);
}

bool ReadBaseline(IEndpointRegistry& registry,
                  const std::wstring& device_id,
                  EndpointBaseline* baseline) {
    if (!baseline) return false;
    if (!registry.FxKeyExists(device_id, &baseline->fx_key_existed)) return false;
    if (!registry.CaptureKeySecurity(device_id, false, &baseline->device_key_security) ||
        !registry.CaptureKeySecurity(device_id, true, &baseline->fx_key_security)) return false;
    if (!baseline->device_key_security.captured ||
        baseline->device_key_security.self_relative_descriptor.empty() ||
        !baseline->fx_key_security.captured ||
        (baseline->fx_key_existed && baseline->fx_key_security.self_relative_descriptor.empty()) ||
        (!baseline->fx_key_existed && !baseline->fx_key_security.self_relative_descriptor.empty())) return false;
    if (!registry.ReadValue(device_id, kFxEndpointEffectValue,
                            &baseline->endpoint_effect) ||
        !registry.ReadValue(device_id, kFxAssociationValue,
                            &baseline->association) ||
        !registry.ReadValue(device_id, kCompositeFxValue,
                            &baseline->composite_fx))
        return false;
    // The complete tree is the authoritative pre-Attach image. The direct
    // root-value list remains a compatibility projection for the current
    // MBEPB005 writer until the tree-aware MBEPB006 codec is installed.
    if (!registry.CaptureFxRegistryTree(device_id, &baseline->registry_tree) ||
        !baseline->registry_tree.captured) return false;
    const auto root = std::find_if(
        baseline->registry_tree.fx_properties_keys.begin(),
        baseline->registry_tree.fx_properties_keys.end(),
        [](const RegistryKeyTreeSnapshot& node) {
            return node.relative_path.empty();
        });
    if (baseline->fx_key_existed !=
        (root != baseline->registry_tree.fx_properties_keys.end())) return false;
    if (root != baseline->registry_tree.fx_properties_keys.end()) {
        if (!root->exists || !root->values_captured || root->class_name.empty()) return false;
        baseline->fx_key_class = root->class_name;
        baseline->fx_values = root->values;
    }
    baseline->fx_values_captured = true;
    return true;
}

bool ValidateBaselineTypes(const EndpointBaseline& baseline) {
    if (baseline.endpoint_effect &&
        baseline.endpoint_effect->kind != RegistryValueKind::String) return false;
    if (baseline.association &&
        baseline.association->kind != RegistryValueKind::String) return false;
    if (baseline.composite_fx &&
        baseline.composite_fx->kind != RegistryValueKind::MultiString) return false;
    return true;
}

bool ReadLiveComposite(IEndpointRegistry& registry,
                       const std::wstring& device_id,
                       const EndpointBaseline& baseline,
                       std::vector<std::wstring>* values) {
    if (!values) return false;
    std::optional<RegistryValue> live;
    if (!registry.ReadValue(device_id, kCompositeFxValue, &live)) return false;
    if (live) {
        if (live->kind != RegistryValueKind::MultiString) return false;
        *values = live->multi_string_value;
        return true;
    }
    if (baseline.composite_fx) {
        *values = baseline.composite_fx->multi_string_value;
    } else if (baseline.endpoint_effect &&
               !EqualOrdinalIgnoreCase(baseline.endpoint_effect->string_value,
                                       kMicBridgeClsid)) {
        values->assign(1, baseline.endpoint_effect->string_value);
    } else {
        values->clear();
    }
    return true;
}

} // namespace

namespace {
bool ValidatePendingInventory(
    const std::vector<EndpointOperationIntent>& pending) {
    for (size_t index = 0; index < pending.size(); ++index) {
        const auto& intent = pending[index];
        if (intent.endpoint_id.empty() || intent.operation_id.size() != 38 ||
            intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id ||
            (intent.kind != EndpointOperationKind::Attach &&
             intent.kind != EndpointOperationKind::Detach) ||
            intent.stage < EndpointOperationStage::IntentPersisted ||
            intent.stage > EndpointOperationStage::BaselineKeyRestored)
            return false;
        for (size_t prior = 0; prior < index; ++prior) {
            if (pending[prior].endpoint_id == intent.endpoint_id)
                return false;
        }
        RecoveryPlan plan;
        if (!BuildRecoveryPlan(intent, &plan)) return false;
    }
    return true;
}
} // namespace

EndpointRecoveryEngine::EndpointRecoveryEngine(
    IEndpointRegistry& registry, IEndpointBaselineStore& baselines,
    IEndpointOperationJournal* journal) noexcept
    : registry_(registry), baselines_(baselines), journal_(journal) {}

RecoveryResult EndpointRecoveryEngine::RecoverPendingOperation(
    const std::wstring& endpoint_id, BindingResult* failure_reason) {
    if (failure_reason) *failure_reason = BindingResult::BaselineFailure;
    if (endpoint_id.empty()) {
        if (failure_reason) *failure_reason = BindingResult::InvalidArgument;
        return RecoveryResult::Failed;
    }
    if (!journal_) {
        if (failure_reason) *failure_reason = BindingResult::Success;
        return RecoveryResult::NoPending; // non-production test seam only
    }
    std::vector<EndpointOperationIntent> pending;
    if (!journal_->LoadPendingRecords(&pending) ||
        !ValidatePendingInventory(pending))
        return RecoveryResult::Failed;
    const EndpointOperationIntent* match = nullptr;
    for (const auto& intent : pending) {
        if (intent.endpoint_id == endpoint_id) {
            match = &intent;
            break;
        }
    }
    if (!match) {
        std::optional<EndpointBaseline> baseline;
        if (!baselines_.Load(endpoint_id, &baseline))
            return RecoveryResult::Failed;
        if (!baseline || !baseline->fx_key_existed ||
            !baseline->registry_tree.captured) {
            if (failure_reason) *failure_reason = BindingResult::Success;
            return RecoveryResult::NoPending;
        }
        bool marker_removed = false;
        if (!registry_.CleanupOrphanedBaselineOwnershipMarker(
                endpoint_id, *baseline, &marker_removed)) {
            if (failure_reason) *failure_reason = BindingResult::RegistryFailure;
            return RecoveryResult::Failed;
        }
        if (failure_reason) *failure_reason = BindingResult::Success;
        return marker_removed ? RecoveryResult::Recovered : RecoveryResult::NoPending;
    }

    // Validate and preserve the exact durable operation identity. Recovery
    // must never manufacture a replacement intent or convert Attach to Detach.
    RecoveryPlan recovery_plan;
    if (!BuildRecoveryPlan(*match, &recovery_plan))
        return RecoveryResult::Failed;

    EndpointRecoveryExecutor executor(
        registry_, baselines_, journal_, endpoint_id);
    const BindingResult restored = executor.Execute(*match, recovery_plan);
    if (failure_reason) *failure_reason = restored;
    return restored == BindingResult::Success
        ? RecoveryResult::Recovered : RecoveryResult::Failed;
}

bool EndpointRecoveryEngine::RecoverAllPending(
    BindingResult* failure_reason,
    std::vector<std::wstring>* recovered_endpoint_ids) {
    if (failure_reason) *failure_reason = BindingResult::BaselineFailure;
    if (!journal_) return false;

    std::vector<EndpointOperationIntent> pending;
    if (!journal_->LoadPendingRecords(&pending) ||
        !ValidatePendingInventory(pending))
        return false;

    std::vector<std::wstring> recovered_endpoints;
    for (const auto& intent : pending) {
        RecoveryPlan plan;
        if (!BuildRecoveryPlan(intent, &plan)) return false;
        EndpointRecoveryExecutor executor(
            registry_, baselines_, journal_, intent.endpoint_id);
        const BindingResult result = executor.Execute(intent, plan);
        if (result != BindingResult::Success) {
            if (failure_reason) *failure_reason = result;
            return false;
        }
        recovered_endpoints.push_back(intent.endpoint_id);
    }

    if (recovered_endpoint_ids)
        *recovered_endpoint_ids = std::move(recovered_endpoints);
    if (failure_reason) *failure_reason = BindingResult::Success;
    return true;
}

bool EndpointRecoveryEngine::CleanupOrphanedBaselineMarker(
    const std::wstring& endpoint_id, bool* marker_removed) {
    if (marker_removed) *marker_removed = false;
    if (endpoint_id.empty()) return false;
    std::optional<EndpointBaseline> baseline;
    if (!baselines_.Load(endpoint_id, &baseline)) return false;
    if (!baseline || !baseline->fx_key_existed ||
        !baseline->registry_tree.captured)
        return true;
    bool removed = false;
    const bool cleaned = registry_.CleanupOrphanedBaselineOwnershipMarker(
        endpoint_id, *baseline, &removed);
    if (marker_removed) *marker_removed = removed;
    return cleaned;
}

EndpointBindingManager::EndpointBindingManager(
    IEndpointRegistry& registry,
    IEndpointBaselineStore& baselines,
    IEndpointValidator& validator,
    IEndpointOperationJournal* journal, bool require_journal) noexcept
    : registry_(registry), baselines_(baselines), validator_(validator),
      journal_(journal), require_journal_(require_journal) {}

bool EndpointBindingManager::RecoverPendingOperations(
    BindingResult* failure_reason) {
    EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
    recovery_gate_satisfied_ = false;
    startup_recovered_endpoints_.clear();
    std::vector<std::wstring> recovered_endpoints;
    const bool recovered = recovery.RecoverAllPending(
        failure_reason, &recovered_endpoints);
    if (recovered) {
        startup_recovered_endpoints_.insert(
            recovered_endpoints.begin(), recovered_endpoints.end());
    }
    recovery_gate_satisfied_ = recovered;
    return recovered;
}

BindingResult EndpointBindingManager::Attach(const std::wstring& device_id) {
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Attach.Start", L"ENTER", device_id);
#endif
    if (device_id.empty()) return BindingResult::InvalidArgument;
    if (require_journal_ && !journal_) return BindingResult::BaselineFailure;
    startup_recovered_endpoints_.erase(device_id);
    if (recovery_gate_satisfied_) {
        EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
        if (!recovery.CleanupOrphanedBaselineMarker(device_id))
            return BindingResult::RegistryFailure;
    }
    if (!recovery_gate_satisfied_) {
        EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
        BindingResult recovery_failure = BindingResult::BaselineFailure;
        const RecoveryResult result =
            recovery.RecoverPendingOperation(device_id, &recovery_failure);
        if (result == RecoveryResult::Failed) return recovery_failure;
    }
    if (!validator_.IsActiveCaptureEndpoint(device_id)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Endpoint", L"Attach.Validate", L"BLOCKED", L"Endpoint is not an active capture device: " + device_id);
#endif
        return BindingResult::InvalidArgument;
    }

    std::optional<EndpointBaseline> saved;
    if (!baselines_.Load(device_id, &saved)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Baseline", L"Attach.Load", L"FAIL", device_id);
#endif
        return BindingResult::BaselineFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Baseline", L"Attach.Load", saved ? L"EXISTING" : L"MISSING", device_id);
#endif

    if (!saved) {
        EndpointBaseline captured;
        if (!ReadBaseline(registry_, device_id, &captured)) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"Baseline", L"Attach.Capture", L"FAIL", device_id);
#endif
            return BindingResult::RegistryFailure;
        }
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Baseline", L"Attach.Capture", L"SUCCESS", device_id);
#endif
        if (!ValidateBaselineTypes(captured))
            return BindingResult::UnexpectedRegistryType;
        if (!baselines_.SaveIfAbsent(device_id, captured)) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"Baseline", L"Attach.Save", L"FAIL", device_id);
#endif
            return BindingResult::BaselineFailure;
        }
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Baseline", L"Attach.Save", L"SUCCESS", device_id);
#endif
        // Re-read so a concurrent first attach cannot cause us to use a stale
        // in-memory baseline if the store reports an already-existing record.
        if (!baselines_.Load(device_id, &saved) || !saved)
            return BindingResult::BaselineFailure;
    }
    if (!ValidateBaselineTypes(*saved))
        return BindingResult::UnexpectedRegistryType;

    // A missing key that existed in the immutable first-capture baseline is
    // reconciled by PrepareAttachSecurity after Journal.Begin. The adapter
    // recreates it only when RegCreateKeyEx confirms that this operation
    // created the key; if another component wins the race, its live key and
    // values are preserved and Attach proceeds from a fresh read.
    const std::wstring association_value =
        saved->association ? saved->association->string_value : kKsNodeTypeAny;
    RegistryValue association;
    association.kind = RegistryValueKind::String;
    association.string_value = association_value;

    std::vector<std::wstring> composite;
    if (!ReadLiveComposite(registry_, device_id, *saved, &composite))
        return BindingResult::UnexpectedRegistryType;
    if (!ContainsClsid(composite)) {
        composite.emplace_back(kMicBridgeClsid);
    } else {
        // If an earlier installation already placed MicBridge in this chain,
        // preserve its position instead of moving it to the end on re-attach.
        bool kept_first = false;
        std::vector<std::wstring> normalized;
        normalized.reserve(composite.size());
        for (const auto& entry : composite) {
            if (EqualOrdinalIgnoreCase(entry, kMicBridgeClsid)) {
                if (kept_first) continue;
                kept_first = true;
            }
            normalized.push_back(entry);
        }
        composite = std::move(normalized);
    }

    // Baseline/file I/O and registry reads may take time. Re-query Core Audio
    // immediately before the first endpoint registry mutation.
    if (!validator_.IsActiveCaptureEndpoint(device_id))
        return BindingResult::InvalidArgument;

    const bool startup_gate_was_satisfied = recovery_gate_satisfied_;
    EndpointOperationIntent operation_intent;
    recovery_gate_satisfied_ = false;
    if (journal_) {
        if (!journal_->Begin(device_id, EndpointOperationKind::Attach,
                             &operation_intent))
            return BindingResult::BaselineFailure;
        if (operation_intent.endpoint_id != device_id ||
            operation_intent.operation_id.size() != 38 ||
            operation_intent.temporary_key_name !=
                L"MBAPO-Txn-" + operation_intent.operation_id ||
            operation_intent.kind != EndpointOperationKind::Attach ||
            operation_intent.stage != EndpointOperationStage::IntentPersisted)
            return BindingResult::BaselineFailure;
    }

    // Persisted intent precedes every ACL or value mutation. The adapter retains
    // both overrides until read-back verification and restoration are complete.
    if (!registry_.PrepareAttachSecurity(device_id, *saved, operation_intent)) {
        diagnostics::WriteDiagnosticLog(
            L"Endpoint", L"Attach.PrepareSecurity", L"FAIL", device_id);
        const bool restore_pending = registry_.AttachSecurityRestorePending();
        const bool restored = !restore_pending ||
            registry_.RestoreAttachSecurity(device_id, *saved);
        diagnostics::WriteDiagnosticLog(
            L"Endpoint", L"Attach.PrepareSecurity.Rollback",
            !restore_pending ? L"NOT_REQUIRED" :
                (restored ? L"SUCCESS" : L"DEFERRED_TO_RECOVERY"),
            device_id);
        return BindingResult::RegistryFailure;
    }
    const auto restore_security = [&]() {
        return registry_.RestoreAttachSecurity(device_id, *saved);
    };

    if (!registry_.WriteValue(device_id, kFxAssociationValue, association)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Write", L"FAIL", device_id);
#endif
        const bool restored = restore_security();
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Rollback", restored ? L"SUCCESS" : L"DEFERRED_TO_RECOVERY", device_id);
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Write", L"SUCCESS", device_id);
#endif
    std::optional<RegistryValue> association_readback;
    if (!registry_.ReadValue(device_id, kFxAssociationValue, &association_readback) ||
        !association_readback ||
        association_readback->kind != RegistryValueKind::String ||
        !EqualOrdinalIgnoreCase(association_readback->string_value, association_value)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Readback", L"FAIL", device_id);
#endif
        const bool restored = restore_security();
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Rollback", restored ? L"SUCCESS" : L"DEFERRED_TO_RECOVERY", device_id);
#endif
        return BindingResult::RegistryFailure;
    }

    RegistryValue composite_value;
    composite_value.kind = RegistryValueKind::MultiString;
    composite_value.multi_string_value = std::move(composite);
    if (!registry_.WriteValue(device_id, kCompositeFxValue, composite_value)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.CompositeFX.Write", L"FAIL", device_id);
#endif
        const bool restored = restore_security();
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Rollback", restored ? L"SUCCESS" : L"DEFERRED_TO_RECOVERY", device_id);
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.CompositeFX.Write", L"SUCCESS", device_id);
#endif
    std::optional<RegistryValue> composite_readback;
    if (!registry_.ReadValue(device_id, kCompositeFxValue, &composite_readback) ||
        !composite_readback ||
        composite_readback->kind != RegistryValueKind::MultiString ||
        composite_readback->multi_string_value != composite_value.multi_string_value) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.CompositeFX.Readback", L"FAIL", device_id);
#endif
        const bool restored = restore_security();
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Association.Rollback", restored ? L"SUCCESS" : L"DEFERRED_TO_RECOVERY", device_id);
#endif
        return BindingResult::RegistryFailure;
    }

    if (!restore_security()) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Attach.Security.Restore", L"FAIL", device_id);
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Attach.ValuesVerifiedAndSecurityRestored", L"SUCCESS", device_id);
#endif
    if (journal_ && !journal_->Complete(device_id, operation_intent.operation_id,
                                         operation_intent.kind, operation_intent.stage)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(
            L"Journal", L"Attach.Complete", L"FAIL", device_id);
#endif
        return BindingResult::BaselineFailure;
    }
    recovery_gate_satisfied_ = startup_gate_was_satisfied;
    return BindingResult::Success;
}

BindingResult EndpointBindingManager::Detach(const std::wstring& device_id) {
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Detach.Start", L"ENTER", device_id);
#endif
    if (device_id.empty()) return BindingResult::InvalidArgument;
    if (require_journal_ && !journal_) return BindingResult::BaselineFailure;
    if (startup_recovered_endpoints_.erase(device_id) != 0)
        return BindingResult::Success;
    if (recovery_gate_satisfied_) {
        EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
        bool marker_removed = false;
        if (!recovery.CleanupOrphanedBaselineMarker(device_id, &marker_removed))
            return BindingResult::RegistryFailure;
        // A verified orphan marker proves a previous recovery reached and
        // completed the original baseline; this Detach request is satisfied.
        if (marker_removed) return BindingResult::Success;
    }
    if (!recovery_gate_satisfied_) {
        EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
        BindingResult recovery_failure = BindingResult::BaselineFailure;
        const RecoveryResult recovered =
            recovery.RecoverPendingOperation(device_id, &recovery_failure);
        if (recovered == RecoveryResult::Failed) return recovery_failure;
        if (recovered == RecoveryResult::Recovered)
            return BindingResult::Success;
    }
    const bool startup_gate_was_satisfied = recovery_gate_satisfied_;
    recovery_gate_satisfied_ = false;
    EndpointBaselineRestorer restorer(registry_, baselines_, journal_);
    const BindingResult restored = restorer.Restore(device_id, nullptr);
    recovery_gate_satisfied_ = restored == BindingResult::Success &&
                               startup_gate_was_satisfied;
    return restored;
}

} // namespace micbridge::device
