#include "device/endpoint_binding_manager.h"

#include <cstdio>
#include <map>
#include <optional>
#include <string>
#include <vector>

using namespace micbridge::device;

namespace {
RegistryValue StringValue(const std::wstring& value);

class FakeRegistry final : public IEndpointRegistry {
public:
    bool fx_key_exists = false;
    std::map<std::wstring, RegistryValue> values;
    std::vector<RegistryKeyTreeSnapshot> descendant_keys;
    bool mutate_descendant_on_composite_write = false;
    bool key_removed = false;
    bool fail_remove_key = false;
    bool fail_security_capture = false;
    bool fail_security_preflight = false;
    int security_preflight_calls = 0;
    bool fail_security_restore = false;
    bool fail_fx_security_restore = false;
    int security_restore_calls = 0;
    bool last_security_restore_target_fx = false;
    std::vector<std::uint8_t> restored_security;
    std::vector<bool> restored_security_targets;
    std::vector<std::vector<std::uint8_t>> restored_security_descriptors;
    std::vector<std::uint8_t> device_security{0x01, 0x00, 0x04, 0x80, 0x10};
    std::vector<std::uint8_t> fx_security{0x01, 0x00, 0x04, 0x80, 0x20};
    bool fail_composite_write = false;
    bool fail_attach_prepare = false;
    bool fail_attach_restore = false;
    int attach_prepare_calls = 0;
    int attach_restore_calls = 0;
    EndpointOperationIntent attach_intent;
    bool attach_intent_received = false;
    std::wstring fail_write_name;
    int registry_mutation_calls = 0;
    bool temporary_key_exists = false;
    bool fail_temporary_create = false;
    bool fail_temporary_open = false;
    bool fail_temporary_population = false;
    bool fail_temporary_publish = false;
    bool temporary_published = false;
    bool ownership_marker_exists = false;
    bool fail_marker_cleanup = false;
    int marker_cleanup_calls = 0;
    int temporary_publish_calls = 0;
    int temporary_create_calls = 0;
    int temporary_open_calls = 0;
    int temporary_population_calls = 0;

    class FakeTemporaryLease final : public IEndpointTemporaryKeyLease {
    public:
        FakeTemporaryLease(int* population_calls, bool* fail_population,
                           int* publish_calls, bool* fail_publish,
                           bool* published, bool* live_exists)
            : population_calls_(population_calls), fail_population_(fail_population),
              publish_calls_(publish_calls), fail_publish_(fail_publish),
              published_(published), live_exists_(live_exists) {}
        bool PopulateAndValidate(const EndpointRegistryTreeSnapshot& snapshot) override {
            ++*population_calls_;
            return snapshot.captured && !*fail_population_;
        }
        bool PopulateAndValidate(const EndpointBaselineRestoreImage& image) override {
            ++*population_calls_;
            return image.fx_key_existed && !image.fx_key_class.empty() &&
                image.fx_key_security.captured &&
                !image.fx_key_security.self_relative_descriptor.empty() &&
                !*fail_population_;
        }
        bool PublishToBaselineKey() override {
            ++*publish_calls_;
            if (*fail_publish_) return false;
            *published_ = true;
            *live_exists_ = true;
            return true;
        }
    private:
        int* population_calls_;
        bool* fail_population_;
        int* publish_calls_;
        bool* fail_publish_;
        bool* published_;
        bool* live_exists_;
    };

    bool CreateBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        const EndpointOperationIntent& intent) override {
        ++temporary_create_calls;
        if (fail_temporary_create || endpoint != intent.endpoint_id ||
            !baseline.fx_key_existed || !baseline.registry_tree.captured ||
            intent.stage != EndpointOperationStage::IntentPersisted ||
            fx_key_exists) return false;
        temporary_key_exists = true; // idempotently represents the same owned pair
        ownership_marker_exists = true;
        return true;
    }
    bool CreateBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaselineRestoreImage& image,
        const EndpointOperationIntent& intent) override {
        EndpointBaseline minimal;
        return BuildMinimalEndpointBaseline(image, &minimal) &&
            CreateBaselineTemporaryKey(endpoint, minimal, intent);
    }
    bool OpenValidatedBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        const EndpointOperationIntent& intent,
        std::unique_ptr<IEndpointTemporaryKeyLease>* lease) override {
        ++temporary_open_calls;
        if (lease) lease->reset();
        if (!lease || fail_temporary_open || !temporary_key_exists ||
            endpoint != intent.endpoint_id || !baseline.fx_key_existed ||
            (intent.stage != EndpointOperationStage::TemporaryKeyCreated &&
             intent.stage != EndpointOperationStage::TemporaryKeyValidated &&
             intent.stage != EndpointOperationStage::TemporaryKeyPublished &&
             intent.stage != EndpointOperationStage::BaselineKeyRestored) ||
            (intent.stage == EndpointOperationStage::TemporaryKeyCreated && fx_key_exists) ||
            ((intent.stage == EndpointOperationStage::TemporaryKeyValidated ||
              intent.stage == EndpointOperationStage::TemporaryKeyPublished ||
              intent.stage == EndpointOperationStage::BaselineKeyRestored) &&
             fx_key_exists && !temporary_published) ||
            ((intent.stage == EndpointOperationStage::TemporaryKeyPublished ||
              intent.stage == EndpointOperationStage::BaselineKeyRestored) &&
             !fx_key_exists))
            return false;
        lease->reset(new FakeTemporaryLease(
            &temporary_population_calls, &fail_temporary_population,
            &temporary_publish_calls, &fail_temporary_publish,
            &temporary_published, &fx_key_exists));
        return true;
    }
    bool OpenValidatedBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaselineRestoreImage& image,
        const EndpointOperationIntent& intent,
        std::unique_ptr<IEndpointTemporaryKeyLease>* lease) override {
        EndpointBaseline minimal;
        return BuildMinimalEndpointBaseline(image, &minimal) &&
            OpenValidatedBaselineTemporaryKey(endpoint, minimal, intent, lease);
    }

    bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        const EndpointOperationIntent& intent) override {
        ++marker_cleanup_calls;
        if (fail_marker_cleanup || endpoint != intent.endpoint_id ||
            !baseline.fx_key_existed ||
            intent.stage != EndpointOperationStage::BaselineKeyRestored ||
            !temporary_published || !ownership_marker_exists)
            return false;
        ownership_marker_exists = false;
        return true;
    }
    bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaselineRestoreImage& image,
        const EndpointOperationIntent& intent) override {
        EndpointBaseline minimal;
        return BuildMinimalEndpointBaseline(image, &minimal) &&
            RemovePublishedBaselineOwnershipMarker(endpoint, minimal, intent);
    }
    bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        bool* removed) override {
        if (removed) *removed = false;
        ++marker_cleanup_calls;
        if (!removed || fail_marker_cleanup || endpoint.empty() ||
            !baseline.fx_key_existed)
            return false;
        if (!ownership_marker_exists) return true;
        if (!temporary_published || !fx_key_exists) return false;
        ownership_marker_exists = false;
        *removed = true;
        return true;
    }
    bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaselineRestoreImage& image,
        bool* removed) override {
        EndpointBaseline minimal;
        if (!BuildMinimalEndpointBaseline(image, &minimal)) {
            if (removed) *removed = false;
            return false;
        }
        return CleanupOrphanedBaselineOwnershipMarker(endpoint, minimal, removed);
    }

    bool FxKeyExists(const std::wstring&, bool* exists) override {
        if (!exists) return false;
        *exists = fx_key_exists;
        return true;
    }
    bool CaptureFxRegistryTree(const std::wstring&,
                               EndpointRegistryTreeSnapshot* snapshot) override {
        if (!snapshot) return false;
        *snapshot = {};
        snapshot->captured = true;
        if (!fx_key_exists) return true;
        RegistryKeyTreeSnapshot root;
        root.exists = true;
        root.class_name = L"FakeOriginalFxClass";
        root.security.captured = true;
        root.security.self_relative_descriptor = fx_security;
        root.values_captured = true;
        for (const auto& entry : values)
            root.values.push_back({entry.first, entry.second});
        snapshot->fx_properties_keys.push_back(std::move(root));
        snapshot->fx_properties_keys.insert(snapshot->fx_properties_keys.end(),
            descendant_keys.begin(), descendant_keys.end());
        return true;
    }
    bool CaptureKeySecurity(const std::wstring&, bool fx_key,
                            RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot || fail_security_capture) return false;
        snapshot->captured = true;
        snapshot->self_relative_descriptor = fx_key
            ? (fx_key_exists ? fx_security : std::vector<std::uint8_t>{})
            : device_security;
        return true;
    }
    bool ReadValue(const std::wstring&, const std::wstring& name,
                   std::optional<RegistryValue>* value) override {
        if (!value) return false;
        auto it = values.find(name);
        if (it == values.end()) value->reset();
        else *value = it->second;
        return true;
    }
    bool WriteValue(const std::wstring&, const std::wstring& name,
                    const RegistryValue& value) override {
        ++registry_mutation_calls;
        if ((!fail_write_name.empty() && name == fail_write_name) ||
            (fail_composite_write && name == kCompositeFxValue)) return false;
        RegistryValue stored = value;
        // Model the Windows adapter's canonical REG_MULTI_SZ readback. The
        // payload marker varies with the entry count so tests catch stale bytes.
        if (stored.kind == RegistryValueKind::MultiString) {
            stored.native_type = 7; // REG_MULTI_SZ
            stored.raw_data = {static_cast<std::uint8_t>(
                stored.multi_string_value.size())};
        }
        values[name] = std::move(stored);
        fx_key_exists = true;
        if (mutate_descendant_on_composite_write &&
            name == kCompositeFxValue && !descendant_keys.empty() &&
            !descendant_keys.front().values.empty()) {
            descendant_keys.front().values.front().value =
                StringValue(L"changed-during-detach");
        }
        return true;
    }
    bool DeleteValue(const std::wstring&, const std::wstring& name) override {
        ++registry_mutation_calls;
        values.erase(name);
        return true;
    }
    bool RemoveFxKeyIfEmpty(const std::wstring&) override {
        ++registry_mutation_calls;
        if (fail_remove_key) return false;
        if (!fx_key_exists) return true;
        if (!values.empty()) return false;
        fx_key_exists = false;
        key_removed = true;
        return !fx_key_exists;
    }
    bool PrepareAttachSecurity(const std::wstring&,
                               const EndpointBaseline& baseline) override {
        ++registry_mutation_calls;
        ++attach_prepare_calls;
        if (fail_attach_prepare || !baseline.device_key_security.captured ||
            !baseline.fx_key_security.captured) return false;
        if (baseline.fx_key_existed && !fx_key_exists) {
            if (!baseline.fx_values_captured) return false;
            for (const auto& item : baseline.fx_values)
                values[item.name] = item.value;
            fx_key_exists = true;
        }
        return true;
    }
    bool PrepareAttachSecurity(const std::wstring& endpoint_id,
                               const EndpointBaseline& baseline,
                               const EndpointOperationIntent& intent) override {
        attach_intent = intent;
        attach_intent_received = true;
        return PrepareAttachSecurity(endpoint_id, baseline);
    }
    bool RestoreAttachSecurity(const std::wstring&,
                               const EndpointBaseline&) override {
        ++registry_mutation_calls;
        ++attach_restore_calls;
        return !fail_attach_restore;
    }
    bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&,
        const RegistryKeySecuritySnapshot& snapshot) override {
        ++security_preflight_calls;
        return !fail_security_preflight && snapshot.captured &&
               !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(const std::wstring&, bool fx_key,
                            const RegistryKeySecuritySnapshot& snapshot) override {
        ++registry_mutation_calls;
        ++security_restore_calls;
        last_security_restore_target_fx = fx_key;
        if (fail_security_restore || (fx_key && fail_fx_security_restore))
            return false;
        restored_security = snapshot.self_relative_descriptor;
        restored_security_targets.push_back(fx_key);
        restored_security_descriptors.push_back(snapshot.self_relative_descriptor);
        return true;
    }
};

class FakeEndpointValidator final : public IEndpointValidator {
public:
    bool active = true;
    std::wstring last_endpoint;
    int checks = 0;
    int deactivate_on_check = 0;
    bool IsActiveCaptureEndpoint(const std::wstring& endpoint_id) override {
        ++checks;
        last_endpoint = endpoint_id;
        if (deactivate_on_check != 0 && checks >= deactivate_on_check)
            active = false;
        return active;
    }
};

class FakeOperationJournal final : public IEndpointOperationJournal {
public:
    std::map<std::wstring, bool> pending;
    std::map<std::wstring, EndpointOperationIntent> pending_records;
    int begin_calls = 0;
    int begin_recovery_calls = 0;
    int complete_calls = 0;
    std::wstring last_completed_operation_id;
    bool fail_begin = false;
    bool fail_complete = false;
    bool fail_update_stage = false;
    int update_stage_calls = 0;
    bool fail_load_pending_records = false;
    mutable int load_pending_records_calls = 0;
    bool Begin(const std::wstring& id) override {
        ++begin_calls;
        if (fail_begin) return false;
        pending[id] = true;
        EndpointOperationIntent record;
        record.endpoint_id = id;
        pending_records[id] = record;
        return true;
    }
    bool Begin(const std::wstring& id, EndpointOperationKind kind,
               EndpointOperationIntent* intent) override {
        ++begin_calls;
        if (fail_begin) return false;
        pending[id] = true;
        EndpointOperationIntent record;
        record.endpoint_id = id;
        record.operation_id = L"{11111111-1111-1111-1111-111111111111}";
        record.temporary_key_name = L"MBAPO-Txn-" + record.operation_id;
        record.kind = kind;
        record.stage = EndpointOperationStage::IntentPersisted;
        pending_records[id] = record;
        if (intent) *intent = record;
        return true;
    }
    bool BeginRecovery(const std::wstring& id,
                       EndpointOperationKind recovery_kind,
                       EndpointOperationIntent* intent) override {
        ++begin_recovery_calls;
        const auto found = pending_records.find(id);
        if (found != pending_records.end()) {
            if (intent) *intent = found->second;
            return true;
        }
        return Begin(id, recovery_kind, intent);
    }
    bool LoadPendingRecords(
        std::vector<EndpointOperationIntent>* intents) const override {
        ++load_pending_records_calls;
        if (!intents || fail_load_pending_records) return false;
        intents->clear();
        for (const auto& item : pending_records)
            intents->push_back(item.second);
        return true;
    }
    bool UpdateStage(const std::wstring& id, const std::wstring& operation_id,
                     EndpointOperationStage expected_stage,
                     EndpointOperationStage next_stage) override {
        ++update_stage_calls;
        if (fail_update_stage) return false;
        const auto found = pending_records.find(id);
        if (found == pending_records.end() ||
            found->second.operation_id != operation_id ||
            found->second.stage != expected_stage ||
            next_stage < expected_stage ||
            (next_stage != expected_stage &&
             static_cast<std::uint32_t>(next_stage) !=
                 static_cast<std::uint32_t>(expected_stage) + 1u))
            return false;
        found->second.stage = next_stage;
        return true;
    }
    bool Complete(const std::wstring& id) override {
        ++complete_calls;
        if (fail_complete) return false;
        const auto found = pending_records.find(id);
        if (found != pending_records.end() && !found->second.operation_id.empty())
            return false;
        pending.erase(id);
        pending_records.erase(id);
        return true;
    }
    bool Complete(const std::wstring& id,
                  const std::wstring& operation_id) override {
        ++complete_calls;
        if (fail_complete) return false;
        const auto found = pending_records.find(id);
        if (found == pending_records.end() ||
            found->second.operation_id != operation_id) return false;
        last_completed_operation_id = found->second.operation_id;
        pending.erase(id);
        pending_records.erase(id);
        return true;
    }
    bool Complete(const std::wstring& id, const std::wstring& operation_id,
                  EndpointOperationKind kind, EndpointOperationStage stage) override {
        const auto found = pending_records.find(id);
        if (found == pending_records.end() || found->second.kind != kind ||
            found->second.stage != stage) return false;
        return Complete(id, operation_id);
    }
};

class FakeBaselineStore final : public IEndpointBaselineStore {
public:
    std::map<std::wstring, EndpointBaseline> records;
    bool Load(const std::wstring& id,
              std::optional<EndpointBaseline>* baseline) override {
        if (!baseline) return false;
        auto it = records.find(id);
        if (it == records.end()) baseline->reset();
        else *baseline = it->second;
        return true;
    }
    bool SaveIfAbsent(const std::wstring& id,
                      const EndpointBaseline& baseline) override {
        records.emplace(id, baseline);
        return true;
    }
};

RegistryValue StringValue(const std::wstring& value) {
    RegistryValue result;
    result.kind = RegistryValueKind::String;
    result.string_value = value;
    return result;
}
RegistryValue MultiValue(std::vector<std::wstring> values) {
    RegistryValue result;
    result.kind = RegistryValueKind::MultiString;
    result.multi_string_value = std::move(values);
    result.native_type = 7; // REG_MULTI_SZ
    result.raw_data = {static_cast<std::uint8_t>(
        result.multi_string_value.size())};
    return result;
}

int failures = 0;
#define CHECK(x) do { if (!(x)) { ++failures; std::printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)

void TestJournalWrapsAttachAndDetachAndRetainsFailedOperation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    CHECK(manager.Attach(L"{DEVICE-JOURNAL-1}") == BindingResult::Success);
    CHECK(journal.begin_calls == 1);
    CHECK(journal.complete_calls == 1);
    CHECK(registry.attach_intent_received);
    CHECK(registry.attach_intent.operation_id ==
          L"{11111111-1111-1111-1111-111111111111}");
    CHECK(registry.attach_intent.temporary_key_name ==
          L"MBAPO-Txn-{11111111-1111-1111-1111-111111111111}");
    CHECK(registry.attach_intent.kind == EndpointOperationKind::Attach);
    CHECK(journal.pending.empty());

    journal.fail_complete = true;
    CHECK(manager.Detach(L"{DEVICE-JOURNAL-1}") == BindingResult::BaselineFailure);
    CHECK(journal.begin_calls == 2);
    CHECK(journal.complete_calls == 2);
    CHECK(journal.pending.find(L"{DEVICE-JOURNAL-1}") != journal.pending.end());

    journal.fail_complete = false;
    CHECK(manager.Detach(L"{DEVICE-JOURNAL-1}") == BindingResult::Success);
    CHECK(journal.begin_calls == 2);
    CHECK(journal.complete_calls == 3);
    CHECK(journal.pending.empty());
    CHECK(registry.values[kFxAssociationValue].string_value == L"{ORIGINAL-ASSOCIATION}");
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 1 && chain[0] == L"{VENDOR-A}");
}


void TestRecoveryBuildsBaselineTemporaryKeyAndResumesEveryDurableBoundary() {
    const std::wstring endpoint = L"{DEVICE-RECOVERY-TEMPORARY-POPULATION}";
    const std::wstring operation_id =
        L"{11111111-1111-1111-1111-111111111111}";
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeOperationJournal journal;

    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {0x01, 0x02};
    baseline.fx_key_security.captured = true;
    baseline.fx_key_security.self_relative_descriptor = {0x03, 0x04};
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.exists = true;
    root.values_captured = true;
    root.class_name = L"OriginalFxClass";
    baseline.fx_key_class = root.class_name;
    root.security.captured = true;
    root.security.self_relative_descriptor = {0x10, 0x20};
    baseline.registry_tree.fx_properties_keys.push_back(root);
    baselines.records.emplace(endpoint, baseline);

    EndpointOperationIntent pending;
    pending.endpoint_id = endpoint;
    pending.operation_id = operation_id;
    pending.temporary_key_name = L"MBAPO-Txn-" + operation_id;
    pending.kind = EndpointOperationKind::Attach;
    pending.stage = EndpointOperationStage::IntentPersisted;
    journal.pending[endpoint] = true;
    journal.pending_records[endpoint] = pending;

    EndpointRecoveryEngine engine(registry, baselines, &journal);
    BindingResult failure = BindingResult::BaselineFailure;

    // Simulate a crash after temporary key/marker creation but before the
    // IntentPersisted -> TemporaryKeyCreated Journal transition.
    journal.fail_update_stage = true;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Failed);
    CHECK(registry.temporary_key_exists);
    CHECK(registry.temporary_create_calls == 1);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::IntentPersisted);

    // Retry the same durable OperationId. The create primitive reopens the
    // existing owned pair, then the Journal transition is persisted.
    journal.fail_update_stage = false;
    registry.fail_temporary_open = true;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Failed);
    CHECK(registry.temporary_create_calls == 2);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::TemporaryKeyCreated);
    CHECK(registry.temporary_open_calls == 1);
    CHECK(registry.temporary_population_calls == 0);

    // A later process resumes from TemporaryKeyCreated, populates and
    // validates the lease, then persists TemporaryKeyValidated.
    registry.fail_temporary_open = false;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Recovered);
    CHECK(failure == BindingResult::Success);
    CHECK(registry.temporary_open_calls == 2);
    CHECK(registry.temporary_population_calls == 1);
    CHECK(journal.pending_records.at(endpoint).operation_id == operation_id);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::TemporaryKeyValidated);
    CHECK(journal.pending_records.at(endpoint).kind ==
          EndpointOperationKind::Attach);

    // Publication can succeed while the durable stage update fails. A restart
    // must reopen the published key, validate it, and retry the same CAS.
    journal.fail_update_stage = true;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Failed);
    CHECK(registry.temporary_published && registry.fx_key_exists);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::TemporaryKeyValidated);
    journal.fail_update_stage = false;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Recovered);
    CHECK(registry.temporary_publish_calls == 2);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::TemporaryKeyPublished);

    // The published tree is re-opened read-only and verified before the
    // durable BaselineKeyRestored transition.
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Recovered);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::BaselineKeyRestored);
    CHECK(registry.temporary_population_calls == 4);

    // A failed typed completion must leave the marker and Journal intact.
    journal.fail_complete = true;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Failed);
    CHECK(journal.pending_records.at(endpoint).stage ==
          EndpointOperationStage::BaselineKeyRestored);
    CHECK(registry.ownership_marker_exists);
    journal.fail_complete = false;

    // Complete the exact original record, then simulate failure during marker
    // cleanup. The Journal is gone, but the marker remains recoverable.
    registry.fail_marker_cleanup = true;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Failed);
    CHECK(journal.pending_records.find(endpoint) == journal.pending_records.end());
    CHECK(registry.ownership_marker_exists);

    // No pending Journal means the next invocation validates the immutable
    // baseline against the published key and retries only marker cleanup.
    registry.fail_marker_cleanup = false;
    CHECK(engine.RecoverPendingOperation(endpoint, &failure) ==
          RecoveryResult::Recovered);
    CHECK(!registry.ownership_marker_exists);
    CHECK(registry.marker_cleanup_calls == 2);
}

void TestRecoverAllPendingUsesOneInventoryAndOriginalIntents() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeOperationJournal journal;
    // Both pending endpoints have an already-absent FxProperties baseline.
    // Keeping the shared FakeRegistry in this neutral state models two distinct
    // endpoint keys without accidentally sharing one endpoint's mutable values.
    registry.fx_key_exists = false;

    const std::wstring endpoints[] = {
        L"{DEVICE-STARTUP-RECOVERY-ONE}",
        L"{DEVICE-STARTUP-RECOVERY-TWO}"
    };
    const std::wstring operation_ids[] = {
        L"{11111111-1111-1111-1111-111111111111}",
        L"{22222222-2222-2222-2222-222222222222}"
    };
    for (size_t index = 0; index < 2; ++index) {
        EndpointBaseline baseline;
        baseline.fx_key_existed = false;
        baseline.device_key_security = {true, {0x10, 0x20}};
        baseline.fx_key_security = {true, {}};
        baseline.fx_values_captured = true;
        baselines.records.emplace(endpoints[index], baseline);

        EndpointOperationIntent intent;
        intent.endpoint_id = endpoints[index];
        intent.operation_id = operation_ids[index];
        intent.temporary_key_name = L"MBAPO-Txn-" + intent.operation_id;
        intent.kind = EndpointOperationKind::Detach;
        intent.stage = EndpointOperationStage::IntentPersisted;
        journal.pending[endpoints[index]] = true;
        journal.pending_records[endpoints[index]] = intent;
    }

    EndpointRecoveryEngine engine(registry, baselines, &journal);
    BindingResult failure = BindingResult::BaselineFailure;
    CHECK(engine.RecoverAllPending(&failure));
    CHECK(failure == BindingResult::Success);
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.pending_records.empty());
    CHECK(journal.complete_calls == 2);
    CHECK(!registry.fx_key_exists);
    CHECK(registry.values.empty());
}

void TestStartupRecoveredDetachDoesNotRunDetachTwice() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-STARTUP-DETACH-CONSUMED}";
    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {}};
    baseline.fx_values_captured = true;
    baselines.records.emplace(endpoint, baseline);
    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = L"{11111111-1111-1111-1111-111111111111}";
    intent.temporary_key_name = L"MBAPO-Txn-" + intent.operation_id;
    intent.kind = EndpointOperationKind::Detach;
    journal.pending[endpoint] = true;
    journal.pending_records[endpoint] = intent;
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.RecoverPendingOperations());
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.pending_records.empty());
    CHECK(journal.complete_calls == 1);
    CHECK(manager.Detach(endpoint) == BindingResult::Success);
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.begin_calls == 0);
    CHECK(journal.complete_calls == 1);
}

void TestStartupRecoveredAttachCanStartRequestedAttachAgain() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-STARTUP-ATTACH-RETRY}";
    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {}};
    baseline.fx_values_captured = true;
    baselines.records.emplace(endpoint, baseline);
    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = L"{11111111-1111-1111-1111-111111111111}";
    intent.temporary_key_name = L"MBAPO-Txn-" + intent.operation_id;
    intent.kind = EndpointOperationKind::Attach;
    journal.pending[endpoint] = true;
    journal.pending_records[endpoint] = intent;
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.RecoverPendingOperations());
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.complete_calls == 1);
    CHECK(manager.Attach(endpoint) == BindingResult::Success);
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.begin_calls == 1);
    CHECK(journal.complete_calls == 2);
}

void TestStartupGateRetriesOrphanMarkerCleanupWithoutJournalRescan() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-ORPHAN-MARKER-AFTER-STARTUP}";
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    registry.ownership_marker_exists = true;
    registry.temporary_published = true;

    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {0x30, 0x40}};
    baseline.fx_values_captured = true;
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.exists = true;
    root.values_captured = true;
    root.class_name = L"OriginalFxClass";
    baseline.fx_key_class = root.class_name;
    root.security.captured = true;
    root.security.self_relative_descriptor = {0x30, 0x40};
    baseline.registry_tree.fx_properties_keys.push_back(root);
    baselines.records.emplace(endpoint, baseline);

    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.RecoverPendingOperations());
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(registry.ownership_marker_exists);
    CHECK(manager.Attach(endpoint) == BindingResult::Success);
    CHECK(!registry.ownership_marker_exists);
    CHECK(registry.marker_cleanup_calls == 1);
    CHECK(journal.load_pending_records_calls == 1);
}

void TestDetachConsumesVerifiedOrphanMarkerWithoutNewOperation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-ORPHAN-MARKER-DETACH}";
    registry.fx_key_exists = true;
    registry.ownership_marker_exists = true;
    registry.temporary_published = true;
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {0x30, 0x40}};
    baseline.fx_values_captured = true;
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.exists = true;
    root.values_captured = true;
    root.class_name = L"OriginalFxClass";
    baseline.fx_key_class = root.class_name;
    root.security.captured = true;
    root.security.self_relative_descriptor = {0x30, 0x40};
    baseline.registry_tree.fx_properties_keys.push_back(root);
    baselines.records.emplace(endpoint, baseline);

    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.RecoverPendingOperations());
    CHECK(manager.Detach(endpoint) == BindingResult::Success);
    CHECK(!registry.ownership_marker_exists);
    CHECK(registry.marker_cleanup_calls == 1);
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.begin_calls == 0);
}

void TestRecoverAllPendingValidatesWholeInventoryBeforeMutation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeOperationJournal journal;
    const std::wstring first = L"{DEVICE-VALID-PENDING}";
    const std::wstring second = L"{DEVICE-INVALID-PENDING}";

    EndpointOperationIntent valid;
    valid.endpoint_id = first;
    valid.operation_id = L"{11111111-1111-1111-1111-111111111111}";
    valid.temporary_key_name = L"MBAPO-Txn-" + valid.operation_id;
    valid.kind = EndpointOperationKind::Detach;
    journal.pending[first] = true;
    journal.pending_records[first] = valid;

    EndpointOperationIntent invalid = valid;
    invalid.endpoint_id = second;
    invalid.operation_id = L"not-a-guid";
    invalid.temporary_key_name = L"MBAPO-Txn-" + invalid.operation_id;
    journal.pending[second] = true;
    journal.pending_records[second] = invalid;

    EndpointRecoveryEngine engine(registry, baselines, &journal);
    BindingResult failure = BindingResult::Success;
    CHECK(!engine.RecoverAllPending(&failure));
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(journal.pending_records.size() == 2);
    CHECK(registry.registry_mutation_calls == 0);
}

void TestRecoverAllPendingFailsClosedWhenJournalCannotLoad() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeOperationJournal journal;
    journal.fail_load_pending_records = true;
    EndpointRecoveryEngine engine(registry, baselines, &journal);
    CHECK(!engine.RecoverAllPending());
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(registry.registry_mutation_calls == 0);
}

void TestProductionBindingGateRejectsMissingJournalBeforeMutation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator, nullptr, true);
    CHECK(manager.Attach(L"{DEVICE-MISSING-PRODUCTION-JOURNAL}") ==
          BindingResult::BaselineFailure);
    CHECK(manager.Detach(L"{DEVICE-MISSING-PRODUCTION-JOURNAL}") ==
          BindingResult::BaselineFailure);
    CHECK(registry.registry_mutation_calls == 0);
}

void TestEndpointRecoveryGateRechecksAfterDirectEndpointOperation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    CHECK(manager.Attach(L"{DEVICE-GATE-CACHE}") == BindingResult::Success);
    CHECK(journal.load_pending_records_calls == 1);
    CHECK(manager.Attach(L"{DEVICE-GATE-CACHE}") == BindingResult::Success);
    CHECK(journal.load_pending_records_calls == 2);
    CHECK(journal.begin_calls == 2);
    CHECK(journal.complete_calls == 2);
}

void TestRecoveryExecutorFailsClosedForUnsupportedStages() {
    const std::wstring endpoint = L"{DEVICE-UNSUPPORTED-RECOVERY-STAGE}";
    const std::wstring operation_id =
        L"{11111111-1111-1111-1111-111111111111}";

    const EndpointOperationKind kinds[] = {
        EndpointOperationKind::Attach, EndpointOperationKind::Detach
    };
    const EndpointOperationStage stages[] = {
        EndpointOperationStage::TemporaryKeyCreated,
        EndpointOperationStage::TemporaryKeyValidated,
        EndpointOperationStage::TemporaryKeyPublished,
        EndpointOperationStage::BaselineKeyRestored
    };

    for (const auto kind : kinds) {
        for (const auto stage : stages) {
            FakeRegistry registry;
            FakeBaselineStore baselines;
            FakeEndpointValidator validator;
            FakeOperationJournal journal;
            EndpointOperationIntent pending;
            pending.endpoint_id = endpoint;
            pending.operation_id = operation_id;
            pending.temporary_key_name = L"MBAPO-Txn-" + operation_id;
            pending.kind = kind;
            pending.stage = stage;
            journal.pending[endpoint] = true;
            journal.pending_records[endpoint] = pending;

            EndpointBindingManager manager(registry, baselines, validator, &journal);
            CHECK(manager.Detach(endpoint) == BindingResult::BaselineFailure);
            CHECK(registry.registry_mutation_calls == 0);
            CHECK(journal.begin_calls == 0);
            CHECK(journal.begin_recovery_calls == 0);
            CHECK(journal.complete_calls == 0);
            CHECK(journal.pending_records.find(endpoint) !=
                  journal.pending_records.end());
            CHECK(journal.pending_records.at(endpoint).operation_id ==
                  operation_id);
            CHECK(journal.pending_records.at(endpoint).kind == kind);
            CHECK(journal.pending_records.at(endpoint).stage == stage);
        }
    }
}

void TestJournalFailureBlocksRegistryMutation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-ONLY}"});
    journal.fail_begin = true;
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    CHECK(manager.Attach(L"{DEVICE-JOURNAL-2}") == BindingResult::BaselineFailure);
    CHECK(journal.begin_calls == 1);
    CHECK(registry.values.find(kFxAssociationValue) == registry.values.end());
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 1);
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == L"{VENDOR-ONLY}");
}

void TestDetachPreflightBlocksBeforeAnyRegistryMutation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    CHECK(manager.Attach(L"{DEVICE-PREFLIGHT-DETACH}") == BindingResult::Success);
    const auto association_before = registry.values[kFxAssociationValue];
    const auto composite_before = registry.values[kCompositeFxValue];
    const int begin_before = journal.begin_calls;
    const int complete_before = journal.complete_calls;
    registry.fail_security_preflight = true;

    CHECK(manager.Detach(L"{DEVICE-PREFLIGHT-DETACH}") == BindingResult::RegistryFailure);
    CHECK(registry.security_preflight_calls == 1);
    CHECK(journal.begin_calls == begin_before);
    CHECK(journal.complete_calls == complete_before);
    CHECK(registry.security_restore_calls == 0);
    CHECK(registry.values[kFxAssociationValue].string_value ==
          association_before.string_value);
    CHECK(registry.values[kCompositeFxValue].multi_string_value ==
          composite_before.multi_string_value);
    CHECK(!registry.key_removed);
}

void TestAttachPreservesVendorEntriesAndTypes() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{VENDOR-ASSOCIATION}");
    registry.values[kFxEndpointEffectValue] = StringValue(L"{VENDOR-LEGACY}");
    registry.values[kCompositeFxValue] =
        MultiValue({L"{VENDOR-A}", L"{VENDOR-B}"});

    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-1}") == BindingResult::Success);
    CHECK(registry.attach_prepare_calls == 1);
    CHECK(registry.attach_restore_calls == 1);
    CHECK(registry.values[kFxAssociationValue].kind == RegistryValueKind::String);
    CHECK(registry.values[kFxAssociationValue].string_value == L"{VENDOR-ASSOCIATION}");
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 3);
    CHECK(chain[0] == L"{VENDOR-A}" && chain[1] == L"{VENDOR-B}");
    CHECK(chain[2] == kMicBridgeClsid);
    CHECK(baselines.records.size() == 1);
    CHECK(baselines.records[L"{DEVICE-1}"].endpoint_effect.has_value());
    CHECK(baselines.records[L"{DEVICE-1}"].device_key_security.captured);
    CHECK(baselines.records[L"{DEVICE-1}"].device_key_security.self_relative_descriptor == registry.device_security);
    CHECK(baselines.records[L"{DEVICE-1}"].fx_key_security.captured);
    CHECK(baselines.records[L"{DEVICE-1}"].fx_key_security.self_relative_descriptor == registry.fx_security);
}

void TestRepeatedAttachDoesNotDuplicateMicBridgeOrReplaceBaseline() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);

    CHECK(manager.Attach(L"{DEVICE-2}") == BindingResult::Success);
    registry.values[kCompositeFxValue].multi_string_value.insert(
        registry.values[kCompositeFxValue].multi_string_value.begin(),
        L"{VENDOR-ADDED-LATER}");
    CHECK(manager.Attach(L"{DEVICE-2}") == BindingResult::Success);

    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 3);
    CHECK(chain[0] == L"{VENDOR-ADDED-LATER}");
    CHECK(chain[1] == L"{VENDOR-A}");
    CHECK(chain[2] == kMicBridgeClsid);
    CHECK(baselines.records.size() == 1);
    CHECK(baselines.records[L"{DEVICE-2}"].composite_fx->multi_string_value.size() == 1);
}

void TestDetachRestoresAssociationAndPreservesLaterVendorEntry() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});

    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-3}") == BindingResult::Success);
    registry.values[kCompositeFxValue].multi_string_value.insert(
        registry.values[kCompositeFxValue].multi_string_value.begin(),
        L"{VENDOR-ADDED-LATER}");
    CHECK(manager.Detach(L"{DEVICE-3}") == BindingResult::Success);
    CHECK(registry.security_restore_calls == 2);
    CHECK(registry.restored_security_targets.size() == 2);
    CHECK(!registry.restored_security_targets[0]);
    CHECK(registry.restored_security_targets[1]);
    CHECK(registry.restored_security_descriptors[0] ==
          baselines.records[L"{DEVICE-3}"].device_key_security.self_relative_descriptor);
    CHECK(registry.restored_security_descriptors[1] ==
          baselines.records[L"{DEVICE-3}"].fx_key_security.self_relative_descriptor);

    CHECK(registry.values[kFxAssociationValue].string_value == L"{ORIGINAL-ASSOCIATION}");
    const auto& restored = registry.values[kCompositeFxValue];
    CHECK(restored.kind == RegistryValueKind::MultiString);
    CHECK(restored.native_type == 7); // REG_MULTI_SZ preserved from baseline
    CHECK(restored.raw_data == std::vector<std::uint8_t>{2}); // re-encoded list
    CHECK(restored.multi_string_value.size() == 2);
    CHECK(restored.multi_string_value[0] == L"{VENDOR-ADDED-LATER}" &&
          restored.multi_string_value[1] == L"{VENDOR-A}");
}

void TestDetachRemovesOnlyMicBridgeAndEmptyCreatedKey() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-4}") == BindingResult::Success);
    CHECK(registry.fx_key_exists);
    CHECK(baselines.records[L"{DEVICE-4}"].fx_key_security.captured);
    CHECK(baselines.records[L"{DEVICE-4}"].fx_key_security.self_relative_descriptor.empty());
    CHECK(manager.Detach(L"{DEVICE-4}") == BindingResult::Success);
    CHECK(registry.values.empty());
    CHECK(registry.key_removed);
    CHECK(registry.security_restore_calls == 1);
    CHECK(!registry.last_security_restore_target_fx);
    CHECK(registry.restored_security_targets.size() == 1);
    CHECK(!registry.restored_security_targets[0]);
    CHECK(registry.restored_security ==
          baselines.records[L"{DEVICE-4}"].device_key_security.self_relative_descriptor);
}

void TestSecurityCaptureFailureBlocksAttachBeforeRegistryWrites() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    registry.fail_security_capture = true;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-SECURITY-CAPTURE-FAIL}") == BindingResult::RegistryFailure);
    CHECK(baselines.records.empty());
    CHECK(registry.values.empty());
}

void TestMalformedCompositeTypeIsRejected() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.values[kCompositeFxValue] = StringValue(L"not-a-multi-string");
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-5}") == BindingResult::UnexpectedRegistryType);
    CHECK(baselines.records.empty());
}
void TestRepeatedAttachKeepsExistingMicBridgePosition() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}", kMicBridgeClsid, L"{VENDOR-B}"});
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-EXISTING}") == BindingResult::Success);
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 3);
    CHECK(chain[0] == L"{VENDOR-A}");
    CHECK(chain[1] == kMicBridgeClsid);
    CHECK(chain[2] == L"{VENDOR-B}");
}
void TestAttachRestoresAssociationWhenCompositeWriteFails() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    registry.fail_write_name = kCompositeFxValue;
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-WRITE-FAIL}") == BindingResult::RegistryFailure);
    CHECK(registry.values[kFxAssociationValue].string_value == L"{ORIGINAL-ASSOCIATION}");
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 1);
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == L"{VENDOR-A}");
}
} // namespace

void TestAttachRejectsInactiveEndpointBeforeRegistryWrites() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    validator.active = false;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-INACTIVE}") == BindingResult::InvalidArgument);
    CHECK(validator.checks == 1);
    CHECK(validator.last_endpoint == L"{DEVICE-INACTIVE}");
    CHECK(registry.values.empty());
    CHECK(baselines.records.empty());
}


void TestAttachRevalidatesEndpointImmediatelyBeforeRegistryWrites() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    FakeEndpointValidator validator;
    validator.deactivate_on_check = 2;
    EndpointBindingManager manager(registry, baselines, validator);

    CHECK(manager.Attach(L"{DEVICE-GOES-INACTIVE}") == BindingResult::InvalidArgument);
    CHECK(validator.checks == 2);
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 1);
    CHECK(registry.values.find(kFxAssociationValue) == registry.values.end());
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == L"{VENDOR-A}");
}

void TestDetachLeavesLegacyEndpointEffectUntouchedWithoutCompositeProperty() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxEndpointEffectValue] = StringValue(L"{LEGACY-APO}");
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-LEGACY}") == BindingResult::Success);
    CHECK(registry.values.find(kCompositeFxValue) != registry.values.end());
    CHECK(manager.Detach(L"{DEVICE-LEGACY}") == BindingResult::Success);
    CHECK(registry.values[kFxEndpointEffectValue].string_value == L"{LEGACY-APO}");
    CHECK(registry.values.find(kCompositeFxValue) != registry.values.end());
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 1);
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == L"{LEGACY-APO}");
}

void TestDetachPreservesLegacyThirdPartyApoInCompositeChain() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxEndpointEffectValue] = StringValue(L"{LEGACY-VENDOR-APO}");
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);

    CHECK(manager.Attach(L"{DEVICE-LEGACY-VENDOR-APO}") == BindingResult::Success);
    const auto attached = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(attached.size() == 2);
    CHECK(attached[0] == L"{LEGACY-VENDOR-APO}");
    CHECK(attached[1] == kMicBridgeClsid);

    CHECK(manager.Detach(L"{DEVICE-LEGACY-VENDOR-APO}") == BindingResult::Success);
    CHECK(registry.values[kFxEndpointEffectValue].string_value == L"{LEGACY-VENDOR-APO}");
    CHECK(registry.values.find(kCompositeFxValue) != registry.values.end());
    const auto& restored = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(restored.size() == 1);
    CHECK(restored[0] == L"{LEGACY-VENDOR-APO}");
}

void TestDetachPreservesMicBridgeThatWasAlreadyInOriginalVendorChain() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] =
        MultiValue({L"{VENDOR-A}", kMicBridgeClsid, L"{VENDOR-B}"});
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-ORIGINAL-MICBRIDGE}") == BindingResult::Success);
    CHECK(manager.Detach(L"{DEVICE-ORIGINAL-MICBRIDGE}") == BindingResult::Success);
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 3);
    CHECK(chain[0] == L"{VENDOR-A}");
    CHECK(chain[1] == kMicBridgeClsid);
    CHECK(chain[2] == L"{VENDOR-B}");
}
void TestDetachDoesNotOverwriteAssociationChangedByAnotherComponent() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-ASSOCIATION-CHANGED}") == BindingResult::Success);
    registry.values[kFxAssociationValue] = StringValue(L"{THIRD-PARTY-UPDATED}");
    CHECK(manager.Detach(L"{DEVICE-ASSOCIATION-CHANGED}") == BindingResult::Success);
    CHECK(registry.values[kFxAssociationValue].string_value == L"{THIRD-PARTY-UPDATED}");
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 1 && chain[0] == L"{VENDOR-A}");
}
void TestDetachPreservesThirdPartyFxValueUpdatedAfterAttach() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    const std::wstring endpoint = L"{DEVICE-THIRD-PARTY-VALUE-UPDATED}";

    registry.fx_key_exists = true;
    RegistryValue vendor_value;
    vendor_value.kind = RegistryValueKind::Raw;
    vendor_value.native_type = 4; // REG_DWORD
    vendor_value.raw_data = {0x11, 0x00, 0x00, 0x00};
    registry.values[L"ThirdPartyValue"] = vendor_value;

    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(endpoint) == BindingResult::Success);

    // A vendor updates its own Registry value while MicBridge is attached.
    registry.values[L"ThirdPartyValue"].raw_data = {0x2A, 0x00, 0x00, 0x00};
    CHECK(manager.Detach(endpoint) == BindingResult::Success);

    const auto found = registry.values.find(L"ThirdPartyValue");
    CHECK(found != registry.values.end());
    CHECK(found->second.kind == RegistryValueKind::Raw);
    CHECK(found->second.native_type == 4);
    CHECK(found->second.raw_data ==
          std::vector<std::uint8_t>({0x2A, 0x00, 0x00, 0x00}));
}

void TestDetachDoesNotRemoveFxKeyContainingUnrelatedValues() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    const std::wstring endpoint = L"{DEVICE-UNRELATED-VALUE}";
    CHECK(manager.Attach(endpoint) == BindingResult::Success);
    RegistryValue unrelated = StringValue(L"keep");
    registry.values[L"ThirdPartyValue"] = unrelated;
    CHECK(manager.Detach(endpoint) == BindingResult::RegistryFailure);
    CHECK(registry.fx_key_exists);
    CHECK(!registry.key_removed);
    CHECK(registry.values.size() == 1);
    CHECK(registry.values[L"ThirdPartyValue"].string_value == L"keep");
    CHECK(registry.values.find(kFxAssociationValue) == registry.values.end());
    CHECK(registry.values.find(kCompositeFxValue) == registry.values.end());
    CHECK(registry.security_restore_calls == 1);
    CHECK(journal.pending.find(endpoint) != journal.pending.end());
}
void TestAttachPreservesPostBaselineFxKeyAndDetachReportsIncomplete() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-FX-APPEARED-AFTER-BASELINE}";

    EndpointBaseline original;
    original.fx_key_existed = false;
    original.fx_values_captured = true;
    original.device_key_security = {true, registry.device_security};
    original.fx_key_security = {true, {}};
    baselines.records.emplace(endpoint, original);

    registry.fx_key_exists = true;
    registry.values[L"{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5"] =
        StringValue(L"WINDOWS-DISABLE-SYSFX");

    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.Attach(endpoint) == BindingResult::Success);
    CHECK(!baselines.records[endpoint].fx_key_existed);
    CHECK(baselines.records[endpoint].fx_key_security.self_relative_descriptor.empty());
    CHECK(registry.values.find(L"{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5") !=
          registry.values.end());

    CHECK(manager.Detach(endpoint) == BindingResult::RegistryFailure);
    CHECK(registry.fx_key_exists);
    CHECK(registry.values.size() == 1);
    CHECK(registry.values.find(L"{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5") !=
          registry.values.end());
    CHECK(registry.values.find(kFxAssociationValue) == registry.values.end());
    CHECK(registry.values.find(kCompositeFxValue) == registry.values.end());
    CHECK(registry.security_restore_calls == 1);
    CHECK(journal.pending.find(endpoint) != journal.pending.end());
    CHECK(!baselines.records[endpoint].fx_key_existed);
    CHECK(baselines.records[endpoint].fx_key_security.self_relative_descriptor.empty());
}

void TestDetachRejectsMalformedLiveCompositeWithoutChangingAssociation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-MALFORMED-DETACH}") == BindingResult::Success);
    registry.values[kFxAssociationValue] = StringValue(kKsNodeTypeAny);
    registry.values[kCompositeFxValue] = StringValue(L"wrong-type");
    CHECK(manager.Detach(L"{DEVICE-MALFORMED-DETACH}") == BindingResult::UnexpectedRegistryType);
    CHECK(registry.values[kFxAssociationValue].string_value == kKsNodeTypeAny);
    CHECK(registry.values[kCompositeFxValue].kind == RegistryValueKind::String);
}


void TestDetachKeepsJournalPendingWhenEmptyFxKeyRemovalFails() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    const std::wstring endpoint = L"{DEVICE-KEY-CLEANUP-FAIL}";
    CHECK(manager.Attach(endpoint) == BindingResult::Success);
    CHECK(registry.fx_key_exists);
    CHECK(journal.pending.find(endpoint) == journal.pending.end());

    registry.fail_remove_key = true;
    CHECK(manager.Detach(endpoint) == BindingResult::RegistryFailure);
    // Detach has already removed MicBridge-owned values and restored the
    // parent ACL. It must not roll those changes back merely because a
    // foreign/empty child key could not be removed. Journal stays pending.
    CHECK(registry.fx_key_exists);
    CHECK(registry.values.empty());
    CHECK(registry.security_restore_calls == 1);
    CHECK(journal.pending.find(endpoint) != journal.pending.end());

    registry.fail_remove_key = false;
    CHECK(manager.Detach(endpoint) == BindingResult::Success);
    CHECK(!registry.fx_key_exists);
    CHECK(registry.values.empty());
    CHECK(journal.pending.find(endpoint) == journal.pending.end());
}

void TestAttachResumesAfterProcessRestartBetweenRegistryWrites() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;

    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}", L"{VENDOR-B}"});

    EndpointBindingManager first_process(registry, baselines, validator);
    CHECK(first_process.Attach(L"{DEVICE-RESTART-ATTACH}") == BindingResult::Success);

    // Simulate the durable state immediately after the first attach write:
    // baseline exists, association is set, CompositeFX is still the old chain.
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}", L"{VENDOR-B}"});

    EndpointBindingManager restarted_process(registry, baselines, validator);
    CHECK(restarted_process.Attach(L"{DEVICE-RESTART-ATTACH}") == BindingResult::Success);
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 3);
    CHECK(chain[0] == L"{VENDOR-A}" && chain[1] == L"{VENDOR-B}");
    CHECK(chain[2] == kMicBridgeClsid);
    CHECK(baselines.records.size() == 1);
}

void TestDetachResumesAfterProcessRestartBetweenCompositeAndAssociationRestore() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}", L"{VENDOR-B}"});

    EndpointBindingManager first_process(registry, baselines, validator);
    CHECK(first_process.Attach(L"{DEVICE-RESTART-DETACH-A}") == BindingResult::Success);

    // Simulate a crash after CompositeFX was restored, but before the
    // Association value was restored.
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}", L"{VENDOR-B}"});

    EndpointBindingManager restarted_process(registry, baselines, validator);
    CHECK(restarted_process.Detach(L"{DEVICE-RESTART-DETACH-A}") == BindingResult::Success);
    CHECK(registry.values[kFxAssociationValue].string_value == L"{ORIGINAL-ASSOCIATION}");
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 2);
    CHECK(chain[0] == L"{VENDOR-A}" && chain[1] == L"{VENDOR-B}");
}

void TestDetachResumesKeyCleanupAfterProcessRestart() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    EndpointBindingManager first_process(registry, baselines, validator);

    CHECK(first_process.Attach(L"{DEVICE-RESTART-KEY-CLEANUP}") == BindingResult::Success);
    CHECK(registry.fx_key_exists);

    // Simulate a crash after the original values were restored/deleted but
    // before the newly-created, now-empty FxProperties key was removed.
    registry.values.clear();
    registry.fx_key_exists = true;
    registry.key_removed = false;

    EndpointBindingManager restarted_process(registry, baselines, validator);
    CHECK(restarted_process.Detach(L"{DEVICE-RESTART-KEY-CLEANUP}") == BindingResult::Success);
    CHECK(registry.values.empty());
    CHECK(!registry.fx_key_exists);
    CHECK(registry.key_removed);
}

void TestDetachCanBeRetriedAfterRollbackAlsoFails() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);

    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-APO-A}", L"{VENDOR-APO-B}"});
    CHECK(manager.Attach(L"{DEVICE-ROLLBACK-RETRY}") == BindingResult::Success);

    // Force the association restore to fail and independently force the
    // CompositeFX rollback write to fail. Detach must report failure.
    registry.fail_write_name = kFxAssociationValue;
    registry.fail_composite_write = true;
    CHECK(manager.Detach(L"{DEVICE-ROLLBACK-RETRY}") == BindingResult::RegistryFailure);

    // The failed rollback leaves a retryable partial state. Once Registry
    // access recovers, another detach must finish restoring the baseline and
    // preserve both third-party APO entries.
    registry.fail_write_name.clear();
    registry.fail_composite_write = false;
    CHECK(manager.Detach(L"{DEVICE-ROLLBACK-RETRY}") == BindingResult::Success);
    CHECK(registry.values[kFxAssociationValue].string_value == L"{ORIGINAL-ASSOCIATION}");
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 2);
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == L"{VENDOR-APO-A}");
    CHECK(registry.values[kCompositeFxValue].multi_string_value[1] == L"{VENDOR-APO-B}");
}

void TestDetachRestoresCompositeWhenAssociationRestoreFails() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    FakeEndpointValidator validator;
    EndpointBindingManager manager(registry, baselines, validator);
    CHECK(manager.Attach(L"{DEVICE-DETACH-WRITE-FAIL}") == BindingResult::Success);
    const auto before = registry.values[kCompositeFxValue].multi_string_value;
    registry.fail_write_name = kFxAssociationValue;
    CHECK(manager.Detach(L"{DEVICE-DETACH-WRITE-FAIL}") == BindingResult::RegistryFailure);
    CHECK(registry.values[kCompositeFxValue].multi_string_value == before);
}

void TestAclRestoreTargetUsesOriginalFxKeyWhenItExisted() {
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.fx_key_class = L"OriginalFxClass";
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {0x30, 0x40}};
    CHECK(DetermineAclRestoreTarget(baseline, true) ==
          AclRestoreTarget::FxPropertiesKey);
    CHECK(DetermineAclRestoreTarget(baseline, false) ==
          AclRestoreTarget::OriginalFxKeyMissing);
}

void TestAclRestoreTargetUsesParentWhenFxKeyWasOriginallyAbsent() {
    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {}};
    CHECK(DetermineAclRestoreTarget(baseline, false) ==
          AclRestoreTarget::EndpointKey);
    // A child created after capture must not change the original ACL target.
    CHECK(DetermineAclRestoreTarget(baseline, true) ==
          AclRestoreTarget::EndpointKey);
}

void TestAclRestoreTargetNeverInventsLegacyAclBaseline() {
    EndpointBaseline legacy;
    legacy.fx_key_existed = true;
    CHECK(DetermineAclRestoreTarget(legacy, true) ==
          AclRestoreTarget::LegacyBaselineUnavailable);

    EndpointBaseline partial;
    partial.device_key_security = {true, {0x10}};
    CHECK(DetermineAclRestoreTarget(partial, true) ==
          AclRestoreTarget::InvalidBaseline);
}

void TestAclRestoreTargetRejectsInconsistentSnapshots() {
    EndpointBaseline missing_device;
    missing_device.fx_key_security = {true, {0x30}};
    CHECK(DetermineAclRestoreTarget(missing_device, true) ==
          AclRestoreTarget::InvalidBaseline);

    EndpointBaseline unexpected_child_snapshot;
    unexpected_child_snapshot.fx_key_existed = false;
    unexpected_child_snapshot.device_key_security = {true, {0x10}};
    unexpected_child_snapshot.fx_key_security = {true, {0x30}};
    CHECK(DetermineAclRestoreTarget(unexpected_child_snapshot, true) ==
          AclRestoreTarget::InvalidBaseline);
}

void TestDetachRetainsJournalWhenAclRestoreFailsAndRetries() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    const std::wstring endpoint = L"{DEVICE-ACL-RETRY}";
    CHECK(manager.Attach(endpoint) == BindingResult::Success);

    // Parent restoration succeeds, but child restoration fails. The Journal
    // must remain pending so recovery can retry both immutable snapshots.
    registry.fail_fx_security_restore = true;
    CHECK(manager.Detach(endpoint) == BindingResult::RegistryFailure);
    CHECK(journal.pending.find(endpoint) != journal.pending.end());
    CHECK(registry.security_restore_calls == 2);
    CHECK(registry.restored_security_targets.size() == 1);
    CHECK(!registry.restored_security_targets[0]);
    CHECK(registry.restored_security_descriptors[0] ==
          baselines.records[endpoint].device_key_security.self_relative_descriptor);

    registry.fail_fx_security_restore = false;
    CHECK(manager.Detach(endpoint) == BindingResult::Success);
    CHECK(journal.pending.find(endpoint) == journal.pending.end());
    CHECK(registry.security_restore_calls == 4);
    CHECK(registry.restored_security_targets.size() == 3);
    CHECK(!registry.restored_security_targets[1]);
    CHECK(registry.restored_security_targets[2]);
    CHECK(registry.restored_security_descriptors[1] ==
          baselines.records[endpoint].device_key_security.self_relative_descriptor);
    CHECK(registry.restored_security_descriptors[2] ==
          baselines.records[endpoint].fx_key_security.self_relative_descriptor);
}

void TestDetachVerifiesNestedUnownedRegistryValues() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});

    RegistryKeyTreeSnapshot nested;
    nested.exists = true;
    nested.relative_path = L"Vendor\\Nested";
    nested.class_name = L"VendorNestedClass";
    nested.values_captured = true;
    nested.values.push_back({L"VendorData", StringValue(L"original")});
    registry.descendant_keys.push_back(nested);

    EndpointBindingManager manager(registry, baselines, validator, &journal);
    const std::wstring endpoint = L"{DEVICE-NESTED-UNOWNED-VERIFY}";
    CHECK(manager.Attach(endpoint) == BindingResult::Success);

    // Simulate an unexpected mutation of a vendor descendant during Detach.
    // The operation must fail closed and leave its durable Journal pending.
    registry.mutate_descendant_on_composite_write = true;
    CHECK(manager.Detach(endpoint) == BindingResult::RegistryFailure);
    CHECK(journal.pending.find(endpoint) != journal.pending.end());
    CHECK(journal.complete_calls == 1); // only the preceding Attach completed
    CHECK(registry.descendant_keys.front().values.front().value.string_value ==
          L"changed-during-detach");

    registry.mutate_descendant_on_composite_write = false;
    CHECK(manager.Detach(endpoint) == BindingResult::Success);
    CHECK(journal.pending.find(endpoint) == journal.pending.end());
}

void TestDetachFailsClosedForLegacyBaselineBeforeRegistryMutation() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-LEGACY-ACL}";
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{MICBRIDGE-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({kMicBridgeClsid});
    EndpointBaseline legacy;
    legacy.fx_key_existed = true;
    baselines.records.emplace(endpoint, legacy);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    CHECK(manager.Detach(endpoint) == BindingResult::BaselineFailure);
    CHECK(journal.begin_calls == 0);
    CHECK(registry.security_restore_calls == 0);
    CHECK(registry.values[kFxAssociationValue].string_value ==
          L"{MICBRIDGE-ASSOCIATION}");
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 1);
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == kMicBridgeClsid);
}

void TestDetachFailsClosedWhenOriginalFxKeyIsMissing() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    const std::wstring endpoint = L"{DEVICE-MISSING-ORIGINAL-FX}";
    registry.fx_key_exists = true;
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.fx_key_class = L"OriginalFxClass";
    baseline.device_key_security = {true, {0x10, 0x20}};
    baseline.fx_key_security = {true, {0x30, 0x40}};
    baselines.records.emplace(endpoint, baseline);
    registry.values[kCompositeFxValue] = MultiValue({kMicBridgeClsid});
    EndpointBindingManager manager(registry, baselines, validator);

    registry.fx_key_exists = false;
    CHECK(manager.Detach(endpoint) == BindingResult::BaselineFailure);
    CHECK(registry.security_restore_calls == 0);
    CHECK(registry.values[kCompositeFxValue].multi_string_value.size() == 1);
    CHECK(registry.values[kCompositeFxValue].multi_string_value[0] == kMicBridgeClsid);
}

void TestAttachRetainsJournalWhenSecurityRestoreFails() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.fx_key_exists = true;
    registry.values[kFxAssociationValue] = StringValue(L"{ORIGINAL-ASSOCIATION}");
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    registry.fail_attach_restore = true;
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    const std::wstring endpoint = L"{DEVICE-ATTACH-ACL-RESTORE-FAIL}";
    CHECK(manager.Attach(endpoint) == BindingResult::RegistryFailure);
    CHECK(journal.begin_calls == 1);
    CHECK(journal.complete_calls == 0);
    CHECK(journal.pending.find(endpoint) != journal.pending.end());
    const std::wstring original_operation_id =
        journal.pending_records.at(endpoint).operation_id;

    // A failed Fx/parent security rollback must leave the original Attach
    // intent recoverable. Detach consumes that exact intent; it must not
    // create a second typed operation or call BeginRecovery.
    registry.fail_attach_restore = false;
    CHECK(manager.Detach(endpoint) == BindingResult::Success);
    CHECK(journal.begin_calls == 1);
    CHECK(journal.begin_recovery_calls == 0);
    CHECK(journal.last_completed_operation_id == original_operation_id);
    CHECK(journal.complete_calls == 1);
    CHECK(journal.pending.find(endpoint) == journal.pending.end());
    CHECK(registry.values[kFxAssociationValue].string_value ==
          L"{ORIGINAL-ASSOCIATION}");
    const auto& restored_chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(restored_chain.size() == 1 && restored_chain[0] == L"{VENDOR-A}");
}

void TestAttachRecreatesMissingFxKeyFromImmutableBaseline() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    const std::wstring endpoint = L"{DEVICE-FX-MISSING-AFTER-BASELINE}";

    EndpointBaseline original;
    original.fx_key_existed = true;
    original.fx_key_class = L"OriginalFxClass";
    original.fx_values_captured = true;
    original.device_key_security = {true, registry.device_security};
    original.fx_key_security = {true, registry.fx_security};
    original.association = StringValue(L"{ORIGINAL-ASSOCIATION}");
    original.composite_fx = MultiValue({L"{VENDOR-A}"});
    original.fx_values = {
        {kFxAssociationValue, *original.association},
        {kCompositeFxValue, *original.composite_fx}
    };
    baselines.records.emplace(endpoint, original);

    // The child key disappeared after the immutable baseline was captured.
    // The adapter may recreate it only when the OS confirms this operation
    // created it, then restore the complete captured value inventory and ACL.
    registry.fx_key_exists = false;
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.Attach(endpoint) == BindingResult::Success);
    CHECK(registry.fx_key_exists);
    CHECK(registry.attach_prepare_calls == 1);
    CHECK(registry.attach_restore_calls == 1);
    CHECK(journal.begin_calls == 1);
    CHECK(journal.complete_calls == 1);
    CHECK(journal.pending.find(endpoint) == journal.pending.end());
    CHECK(registry.values[kFxAssociationValue].string_value ==
          L"{ORIGINAL-ASSOCIATION}");
    const auto& chain = registry.values[kCompositeFxValue].multi_string_value;
    CHECK(chain.size() == 2);
    CHECK(chain[0] == L"{VENDOR-A}" && chain[1] == kMicBridgeClsid);
    CHECK(baselines.records[endpoint].fx_key_existed);
    CHECK(baselines.records[endpoint].fx_key_security.self_relative_descriptor ==
          original.fx_key_security.self_relative_descriptor);
    CHECK(baselines.records[endpoint].fx_values.size() == original.fx_values.size());
}

void TestAttachPrepareFailureRetainsJournalWithoutValueWrites() {
    FakeRegistry registry;
    FakeBaselineStore baselines;
    FakeEndpointValidator validator;
    FakeOperationJournal journal;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}"});
    registry.fail_attach_prepare = true;
    EndpointBindingManager manager(registry, baselines, validator, &journal);
    CHECK(manager.Attach(L"{DEVICE-ATTACH-ACL-PREPARE-FAIL}") == BindingResult::RegistryFailure);
    CHECK(journal.begin_calls == 1);
    CHECK(journal.complete_calls == 0);
    CHECK(registry.values.find(kFxAssociationValue) == registry.values.end());
}

int main() {
    TestDetachRetainsJournalWhenAclRestoreFailsAndRetries();
    TestDetachVerifiesNestedUnownedRegistryValues();
    TestDetachFailsClosedForLegacyBaselineBeforeRegistryMutation();
    TestDetachFailsClosedWhenOriginalFxKeyIsMissing();
    TestAclRestoreTargetUsesOriginalFxKeyWhenItExisted();
    TestAclRestoreTargetUsesParentWhenFxKeyWasOriginallyAbsent();
    TestAclRestoreTargetNeverInventsLegacyAclBaseline();
    TestAclRestoreTargetRejectsInconsistentSnapshots();
    TestJournalWrapsAttachAndDetachAndRetainsFailedOperation();
    TestProductionBindingGateRejectsMissingJournalBeforeMutation();
    TestEndpointRecoveryGateRechecksAfterDirectEndpointOperation();
    TestRecoveryExecutorFailsClosedForUnsupportedStages();
    TestRecoverAllPendingUsesOneInventoryAndOriginalIntents();
    TestStartupRecoveredDetachDoesNotRunDetachTwice();
    TestStartupRecoveredAttachCanStartRequestedAttachAgain();
    TestStartupGateRetriesOrphanMarkerCleanupWithoutJournalRescan();
    TestDetachConsumesVerifiedOrphanMarkerWithoutNewOperation();
    TestRecoverAllPendingValidatesWholeInventoryBeforeMutation();
    TestRecoverAllPendingFailsClosedWhenJournalCannotLoad();
    TestRecoveryBuildsBaselineTemporaryKeyAndResumesEveryDurableBoundary();
    TestDetachPreflightBlocksBeforeAnyRegistryMutation();
    TestAttachRetainsJournalWhenSecurityRestoreFails();
    TestAttachRecreatesMissingFxKeyFromImmutableBaseline();
    TestAttachPrepareFailureRetainsJournalWithoutValueWrites();
    TestJournalFailureBlocksRegistryMutation();
    TestAttachPreservesVendorEntriesAndTypes();
    TestRepeatedAttachDoesNotDuplicateMicBridgeOrReplaceBaseline();
    TestRepeatedAttachKeepsExistingMicBridgePosition();
    TestDetachRestoresAssociationAndPreservesLaterVendorEntry();
    TestDetachRemovesOnlyMicBridgeAndEmptyCreatedKey();
    TestMalformedCompositeTypeIsRejected();
    TestSecurityCaptureFailureBlocksAttachBeforeRegistryWrites();
    TestAttachRestoresAssociationWhenCompositeWriteFails();
    TestAttachRejectsInactiveEndpointBeforeRegistryWrites();
    TestAttachRevalidatesEndpointImmediatelyBeforeRegistryWrites();
    TestDetachLeavesLegacyEndpointEffectUntouchedWithoutCompositeProperty();
    TestDetachPreservesLegacyThirdPartyApoInCompositeChain();
    TestDetachPreservesMicBridgeThatWasAlreadyInOriginalVendorChain();
    TestDetachDoesNotOverwriteAssociationChangedByAnotherComponent();
    TestDetachDoesNotRemoveFxKeyContainingUnrelatedValues();
    TestAttachPreservesPostBaselineFxKeyAndDetachReportsIncomplete();
    TestDetachRejectsMalformedLiveCompositeWithoutChangingAssociation();
    TestDetachRestoresCompositeWhenAssociationRestoreFails();
    TestDetachCanBeRetriedAfterRollbackAlsoFails();
    TestAttachResumesAfterProcessRestartBetweenRegistryWrites();
    TestDetachResumesAfterProcessRestartBetweenCompositeAndAssociationRestore();
    TestDetachResumesKeyCleanupAfterProcessRestart();
    TestDetachKeepsJournalPendingWhenEmptyFxKeyRemovalFails();
    std::printf("endpoint_binding_tests: %s (%d failures)\n",
                failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
