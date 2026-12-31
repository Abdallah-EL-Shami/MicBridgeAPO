#include "device/endpoint_binding_manager.h"
#include "device/endpoint_recovery_plan.h"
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

bool RestoreValue(IEndpointRegistry& registry,
                  const std::wstring& device_id,
                  const std::wstring& value_name,
                  const std::optional<RegistryValue>& previous) {
    return previous ? registry.WriteValue(device_id, value_name, *previous)
                    : registry.DeleteValue(device_id, value_name);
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
        if (!root->exists || !root->values_captured) return false;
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

// Shared baseline restore primitive used by explicit Detach and the
// independent recovery coordinator. Defined below the Attach implementation.
BindingResult RestoreEndpointToBaseline(
    IEndpointRegistry& registry, IEndpointBaselineStore& baselines,
    IEndpointOperationJournal* journal, const std::wstring& device_id,
    const EndpointOperationIntent* original_intent);

// The coordinator owns inventory validation and plan construction. The
// executor owns action dispatch and refuses stages whose transactional
// recovery semantics are not implemented yet.
class EndpointRecoveryExecutor final {
public:
    EndpointRecoveryExecutor(IEndpointRegistry& registry,
                             IEndpointBaselineStore& baselines,
                             IEndpointOperationJournal* journal,
                             const std::wstring& endpoint_id) noexcept
        : registry_(registry), baselines_(baselines), journal_(journal),
          endpoint_id_(endpoint_id) {}

    BindingResult Execute(const EndpointOperationIntent& intent,
                          const RecoveryPlan& plan) {
        if (intent.endpoint_id != endpoint_id_ ||
            intent.kind != plan.original_kind ||
            intent.stage != plan.durable_stage)
            return BindingResult::BaselineFailure;

        switch (plan.action) {
        case RecoveryAction::RestoreBaseline:
            // IntentPersisted is durable before the first Registry mutation
            // for both Attach and Detach, so restoring the immutable baseline
            // is the only action currently safe to execute at this stage.
            if (plan.durable_stage != EndpointOperationStage::IntentPersisted)
                return BindingResult::BaselineFailure;
            return RestoreEndpointToBaseline(
                registry_, baselines_, journal_, endpoint_id_, &intent);

        case RecoveryAction::ResumeTemporaryKeyConstruction:
        case RecoveryAction::PublishValidatedTemporaryKey:
        case RecoveryAction::FinishPublishedBaselineRestore:
        case RecoveryAction::FinalizeJournalThenCleanupMarker:
        default:
            // Do not route later transactional stages through generic restore.
            // Their temp-key/marker-specific recovery contracts are not wired
            // to the production Registry adapter yet.
            return BindingResult::BaselineFailure;
        }
    }

private:
    IEndpointRegistry& registry_;
    IEndpointBaselineStore& baselines_;
    IEndpointOperationJournal* journal_;
    std::wstring endpoint_id_;
};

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
        return RecoveryResult::NoPending;
    }
    std::vector<EndpointOperationIntent> pending;
    if (!journal_->LoadPendingRecords(&pending))
        return RecoveryResult::Failed;
    const EndpointOperationIntent* match = nullptr;
    for (const auto& intent : pending) {
        if (intent.endpoint_id != endpoint_id) continue;
        if (match) return RecoveryResult::Failed;
        if (intent.operation_id.size() != 38 ||
            intent.temporary_key_name != L"MBAPO-Txn-" + intent.operation_id ||
            (intent.kind != EndpointOperationKind::Attach &&
             intent.kind != EndpointOperationKind::Detach) ||
            intent.stage < EndpointOperationStage::IntentPersisted ||
            intent.stage > EndpointOperationStage::BaselineKeyRestored)
            return RecoveryResult::Failed;
        match = &intent;
    }
    if (!match) {
        if (failure_reason) *failure_reason = BindingResult::Success;
        return RecoveryResult::NoPending;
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

EndpointBindingManager::EndpointBindingManager(
    IEndpointRegistry& registry,
    IEndpointBaselineStore& baselines,
    IEndpointValidator& validator,
    IEndpointOperationJournal* journal) noexcept
    : registry_(registry), baselines_(baselines), validator_(validator),
      journal_(journal) {}

BindingResult EndpointBindingManager::Attach(const std::wstring& device_id) {
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Attach.Start", L"ENTER", device_id);
#endif
    if (device_id.empty()) return BindingResult::InvalidArgument;
    EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
    BindingResult recovery_failure = BindingResult::BaselineFailure;
    if (recovery.RecoverPendingOperation(device_id, &recovery_failure) ==
        RecoveryResult::Failed)
        return recovery_failure;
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

    EndpointOperationIntent operation_intent;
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
    if (journal_ && !journal_->Complete(device_id)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(
            L"Journal", L"Attach.Complete", L"FAIL", device_id);
#endif
        return BindingResult::BaselineFailure;
    }
    return BindingResult::Success;
}

BindingResult RestoreEndpointToBaseline(
    IEndpointRegistry& registry, IEndpointBaselineStore& baselines,
    IEndpointOperationJournal* journal, const std::wstring& device_id,
    const EndpointOperationIntent* original_intent) {
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Detach.Start", L"ENTER", device_id);
#endif
    if (device_id.empty()) return BindingResult::InvalidArgument;

    std::optional<EndpointBaseline> saved;
    if (!baselines.Load(device_id, &saved) || !saved) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Baseline", L"Detach.Load", L"FAIL", device_id);
#endif
        return BindingResult::BaselineFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Baseline", L"Detach.Load", L"SUCCESS", device_id);
#endif
    if (!ValidateBaselineTypes(*saved))
        return BindingResult::UnexpectedRegistryType;
    // Legacy baselines did not capture the complete FxProperties inventory.
    // Refuse restore before Journal or Registry mutation; do not recapture the
    // already-modified live key and misrepresent it as the original state.
    if (!saved->fx_values_captured)
        return BindingResult::BaselineFailure;

    // Resolve the ACL target from the immutable baseline, not from the current
    // shape of the Registry. Fail closed for legacy/inconsistent baselines and
    // when an originally-present FxProperties key has disappeared.
    bool live_fx_key_exists = false;
    if (!registry.FxKeyExists(device_id, &live_fx_key_exists))
        return BindingResult::RegistryFailure;
    const AclRestoreTarget acl_target =
        DetermineAclRestoreTarget(*saved, live_fx_key_exists);
    switch (acl_target) {
    case AclRestoreTarget::EndpointKey:
    case AclRestoreTarget::FxPropertiesKey:
        break;
    case AclRestoreTarget::LegacyBaselineUnavailable:
    case AclRestoreTarget::InvalidBaseline:
    case AclRestoreTarget::OriginalFxKeyMissing:
        return BindingResult::BaselineFailure;
    }

    // The original endpoint parent descriptor is always part of the restore
    // point. If FxProperties existed at first capture, its independent
    // descriptor is equally mandatory; never substitute the parent's ACL.
    if (!registry.ValidateSecurityDescriptor(saved->device_key_security) ||
        (saved->fx_key_existed &&
         !registry.ValidateSecurityDescriptor(saved->fx_key_security)))
        return BindingResult::BaselineFailure;

    // Parent DACL propagation affects the complete descendant tree. This
    // read-only preflight must pass before Journal.Begin or any Registry write.
    if (!registry.PreflightParentSecurityRestore(
            device_id, saved->device_key_security))
        return BindingResult::RegistryFailure;

    // Read and validate the complete live state before the first mutation.
    // A malformed CompositeFX value must never leave a half-detached endpoint.
    std::optional<RegistryValue> current_association;
    std::optional<RegistryValue> live_composite;
    if (!registry.ReadValue(device_id, kFxAssociationValue,
                             &current_association) ||
        !registry.ReadValue(device_id, kCompositeFxValue, &live_composite))
        return BindingResult::RegistryFailure;
    if (live_composite &&
        live_composite->kind != RegistryValueKind::MultiString) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.CompositeFX.Validate", L"FAIL", device_id + L" unexpected registry type");
#endif
        return BindingResult::UnexpectedRegistryType;
    }

    // Capture the current non-MicBridge values immediately before Detach.
    // Comparing against this live snapshot preserves legitimate changes made
    // by Windows or other APO vendors since the original Attach.
    EndpointRegistryTreeSnapshot unowned_tree_before_detach;
    if (!CaptureFxTree(registry, device_id, &unowned_tree_before_detach))
        return BindingResult::RegistryFailure;

    const std::wstring installed_association =
        saved->association ? saved->association->string_value : kKsNodeTypeAny;
    const bool restore_association =
        current_association &&
        current_association->kind == RegistryValueKind::String &&
        EqualOrdinalIgnoreCase(current_association->string_value,
                               installed_association);

    // Detach starts from the current CompositeFX value. The legacy
    // EndpointEffect value is intentionally left untouched.
    std::vector<std::wstring> current_composite;
    if (live_composite) {
        current_composite = live_composite->multi_string_value;
    } else if (saved->composite_fx) {
        current_composite = saved->composite_fx->multi_string_value;
    }

    const bool original_had_micbridge = saved->composite_fx &&
        ContainsClsid(saved->composite_fx->multi_string_value);
    if (original_had_micbridge) {
        if (!ContainsClsid(current_composite))
            current_composite.emplace_back(kMicBridgeClsid);
        bool kept_first = false;
        std::vector<std::wstring> normalized;
        normalized.reserve(current_composite.size());
        for (const auto& entry : current_composite) {
            if (EqualOrdinalIgnoreCase(entry, kMicBridgeClsid)) {
                if (kept_first) continue;
                kept_first = true;
            }
            normalized.push_back(entry);
        }
        current_composite = std::move(normalized);
    } else {
        current_composite = WithoutMicBridge(current_composite);
        // Remove only MicBridge's own CLSID. A legacy EndpointEffect value
        // may identify a third-party APO and must remain in CompositeFX.
    }

    std::optional<RegistryValue> desired_composite;
    // An originally absent CompositeFX must remain absent when removing
    // MicBridge leaves no vendor entries. Reuse the live value only when
    // third-party entries remain and therefore need to be preserved.
    const RegistryValue* composite_template = saved->composite_fx
        ? &*saved->composite_fx
        : (!current_composite.empty() && live_composite
            ? &*live_composite : nullptr);
    if (composite_template) {
        // Preserve the native Registry type from the captured/live value.
        // If conflict-aware edits changed the list, discard its old serialized
        // bytes so the Windows adapter re-encodes the updated MULTI_SZ.
        RegistryValue restored = *composite_template;
        if (restored.multi_string_value != current_composite)
            restored.raw_data.clear();
        restored.kind = RegistryValueKind::MultiString;
        restored.multi_string_value = current_composite;
        desired_composite = std::move(restored);
    } else if (!current_composite.empty()) {
        RegistryValue retained;
        retained.kind = RegistryValueKind::MultiString;
        retained.multi_string_value = current_composite;
        desired_composite = std::move(retained);
    }

    // A Recovery execution consumes the already-durable original intent.
    // Only a new, user-requested Detach may create a fresh typed intent here.
    EndpointOperationIntent operation_intent;
    if (original_intent) {
        operation_intent = *original_intent;
        RecoveryPlan recovery_plan;
        if (operation_intent.endpoint_id != device_id ||
            !BuildRecoveryPlan(operation_intent, &recovery_plan))
            return BindingResult::BaselineFailure;
    } else if (journal) {
        if (!journal->Begin(device_id, EndpointOperationKind::Detach,
                            &operation_intent))
            return BindingResult::BaselineFailure;
        RecoveryPlan detach_plan;
        if (operation_intent.endpoint_id != device_id ||
            operation_intent.kind != EndpointOperationKind::Detach ||
            operation_intent.stage != EndpointOperationStage::IntentPersisted ||
            !BuildRecoveryPlan(operation_intent, &detach_plan))
            return BindingResult::BaselineFailure;
    }

    // Write CompositeFX first. If restoring the association then fails,
    // put the original live CompositeFX value back before reporting failure.
    bool composite_changed = false;
    if (desired_composite) {
        if (!live_composite ||
            live_composite->kind != desired_composite->kind ||
            live_composite->multi_string_value !=
                desired_composite->multi_string_value) {
            if (!registry.WriteValue(device_id, kCompositeFxValue,
                                      *desired_composite)) {
#ifdef _WIN32
                diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.CompositeFX.Restore", L"FAIL", device_id);
#endif
                return BindingResult::RegistryFailure;
            }
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.CompositeFX.Restore", L"SUCCESS", device_id);
#endif
            composite_changed = true;
        }
    } else if (live_composite) {
        if (!registry.DeleteValue(device_id, kCompositeFxValue)) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.CompositeFX.Delete", L"FAIL", device_id);
#endif
            return BindingResult::RegistryFailure;
        }
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.CompositeFX.Delete", L"SUCCESS", device_id);
#endif
        composite_changed = true;
    }

    if (restore_association) {
        const bool association_ok = saved->association
            ? registry.WriteValue(device_id, kFxAssociationValue,
                                   *saved->association)
            : registry.DeleteValue(device_id, kFxAssociationValue);
        if (!association_ok) {
            bool rollback_ok = true;
            if (composite_changed) {
                if (live_composite)
                    rollback_ok = registry.WriteValue(device_id, kCompositeFxValue, *live_composite);
                else
                    rollback_ok = registry.DeleteValue(device_id, kCompositeFxValue);
            }
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.Association.Restore", L"FAIL", device_id);
            if (composite_changed) diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.CompositeFX.Rollback", rollback_ok ? L"SUCCESS" : L"FAIL", device_id);
#endif
            return BindingResult::RegistryFailure;
        }
    }

    bool fx_key_cleanup_verified = true;
    if (!saved->fx_key_existed) {
        const bool cleanup_call_succeeded =
            registry.RemoveFxKeyIfEmpty(device_id);
        bool fx_key_still_exists = false;
        if (!registry.FxKeyExists(device_id, &fx_key_still_exists)) {
#ifdef _WIN32
            diagnostics::WriteDiagnosticLog(
                L"Registry", L"Detach.EmptyFxKey.Verify", L"FAIL",
                device_id + L" unable_to_query_final_key_state");
#endif
            return BindingResult::RegistryFailure;
        }
        fx_key_cleanup_verified = !fx_key_still_exists;
#ifdef _WIN32
        if (fx_key_cleanup_verified) {
            diagnostics::WriteDiagnosticLog(
                L"Registry", L"Detach.EmptyFxKey.Remove",
                cleanup_call_succeeded ? L"VERIFIED_ABSENT" : L"VERIFIED_ABSENT_AFTER_REPORTED_ERROR",
                device_id);
        } else {
            diagnostics::WriteDiagnosticLog(
                L"Registry", L"Detach.EmptyFxKey.Remove", L"INCOMPLETE",
                device_id +
                L" baseline_fx_key_existed=0 live_fx_key_exists=1" +
                L" action=preserved_remaining_content_no_value_rollback");
        }
#endif
    }

    // Restore the parent first, then the originally-existing child. The
    // child is restored last so its captured descriptor is authoritative even
    // when Windows recalculates inherited ACEs after the parent is restored.
    // Keep the durable Journal pending if either operation fails; retrying
    // both restores is safe and uses only the immutable first-capture baseline.
    if (!registry.RestoreKeySecurity(device_id, false,
                                     saved->device_key_security)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.ParentSecurity.Restore", L"FAIL", device_id);
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.ParentSecurity.Restore", L"SUCCESS", device_id);
#endif
    if (saved->fx_key_existed &&
        !registry.RestoreKeySecurity(device_id, true,
                                     saved->fx_key_security)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.FxSecurity.Restore", L"FAIL", device_id);
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    if (saved->fx_key_existed)
        diagnostics::WriteDiagnosticLog(L"Registry", L"Detach.FxSecurity.Restore", L"SUCCESS", device_id);
#endif

    // Read back the restored MicBridge-owned values before completing the
    // operation. Preserve a third-party association changed during attach.
    std::optional<RegistryValue> final_association;
    std::optional<RegistryValue> final_composite;
    if (!registry.ReadValue(device_id, kFxAssociationValue, &final_association) ||
        !registry.ReadValue(device_id, kCompositeFxValue, &final_composite)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(
            L"Endpoint", L"Detach.FinalValues.Verify", L"FAIL",
            device_id + L" readback_failed");
#endif
        return BindingResult::RegistryFailure;
    }
    const auto& expected_association =
        restore_association ? saved->association : current_association;
    if (!RegistryValuesEqual(final_association, expected_association) ||
        !RegistryValuesEqual(final_composite, desired_composite)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(
            L"Endpoint", L"Detach.FinalValues.Verify", L"FAIL",
            device_id + L" restored_values_do_not_match_expected_state");
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(
        L"Endpoint", L"Detach.FinalValues.Verify", L"VERIFIED", device_id);
#endif

    if (!VerifyUnownedFxValuesUnchanged(
            registry, device_id, unowned_tree_before_detach)) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(
            L"Endpoint", L"Detach.UnownedFxValues.Verify", L"INCOMPLETE",
            device_id + L" non_micbridge_values_changed_during_detach");
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(
        L"Endpoint", L"Detach.UnownedFxValues.Verify", L"VERIFIED", device_id);
#endif

    bool final_fx_key_exists = false;
    if (!registry.FxKeyExists(device_id, &final_fx_key_exists))
        return BindingResult::RegistryFailure;
    if (final_fx_key_exists != saved->fx_key_existed) {
#ifdef _WIN32
        diagnostics::WriteDiagnosticLog(
            L"Endpoint", L"Detach.FinalState.Verify", L"INCOMPLETE",
            device_id + L" baseline_fx_key_existed=" +
            std::to_wstring(saved->fx_key_existed ? 1 : 0) +
            L" live_fx_key_exists=" +
            std::to_wstring(final_fx_key_exists ? 1 : 0) +
            L" action=journalkept_pending");
#endif
        return BindingResult::RegistryFailure;
    }
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(
        L"Endpoint", L"Detach.FinalState.Verify", L"VERIFIED", device_id);
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Detach.RegistryRestore", L"SUCCESS", device_id);
#endif
    if (journal && !journal->Complete(device_id))
        return BindingResult::BaselineFailure;
    return BindingResult::Success;
}

BindingResult EndpointBindingManager::Detach(const std::wstring& device_id) {
#ifdef _WIN32
    diagnostics::WriteDiagnosticLog(L"Endpoint", L"Detach.Start", L"ENTER", device_id);
#endif
    if (device_id.empty()) return BindingResult::InvalidArgument;
    EndpointRecoveryEngine recovery(registry_, baselines_, journal_);
    BindingResult recovery_failure = BindingResult::BaselineFailure;
    const RecoveryResult recovered =
        recovery.RecoverPendingOperation(device_id, &recovery_failure);
    if (recovered == RecoveryResult::Failed)
        return recovery_failure;
    if (recovered == RecoveryResult::Recovered)
        return BindingResult::Success;
    return RestoreEndpointToBaseline(registry_, baselines_, journal_, device_id,
                                       nullptr);
}

} // namespace micbridge::device
