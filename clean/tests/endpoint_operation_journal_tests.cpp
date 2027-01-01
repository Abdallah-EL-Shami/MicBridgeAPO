#include "platform/windows/endpoint_operation_journal.h"
#include "platform/windows/registry_ownership_transaction.h"
#include <windows.h>
#include <objbase.h>
#include <atomic>
#include <cstdlib>
#include <iostream>
#include <map>
#include <optional>
#include <string>
#include <thread>
#include <vector>

using micbridge::platform::windows::FileEndpointOperationJournal;
using namespace micbridge::device;

namespace {
class CrashRegistry final : public IEndpointRegistry {
public:
    std::map<std::wstring, RegistryValue> values;
    bool fail_composite = false;
    int composite_write_count = 0;
    int fail_composite_write_number = -1;
    bool fail_association_delete = false;
    bool FxKeyExists(const std::wstring&, bool* exists) override {
        if (!exists) return false;
        *exists = true;
        return true;
    }
    bool CaptureFxRegistryTree(
        const std::wstring&, EndpointRegistryTreeSnapshot* snapshot) override {
        if (!snapshot) return false;
        *snapshot = {};
        snapshot->captured = true;
        RegistryKeyTreeSnapshot root;
        root.exists = true;
        root.class_name = L"CrashFxPropertiesClass";
        root.values_captured = true;
        root.values.reserve(values.size());
        for (const auto& entry : values)
            root.values.push_back({entry.first, entry.second});
        snapshot->fx_properties_keys.push_back(std::move(root));
        return true;
    }
    bool CaptureKeySecurity(const std::wstring&, bool,
                            RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot) return false;
        snapshot->captured = true;
        snapshot->self_relative_descriptor = {0x01, 0x00, 0x04, 0x80};
        return true;
    }
    bool ReadValue(const std::wstring&, const std::wstring& name,
                   std::optional<RegistryValue>* value) override {
        if (!value) return false;
        const auto it = values.find(name);
        if (it == values.end()) value->reset(); else *value = it->second;
        return true;
    }
    bool WriteValue(const std::wstring&, const std::wstring& name,
                    const RegistryValue& value) override {
        if (name == kCompositeFxValue) {
            ++composite_write_count;
            if (fail_composite ||
                composite_write_count == fail_composite_write_number) return false;
        }
        values[name] = value;
        return true;
    }
    bool DeleteValue(const std::wstring&, const std::wstring& name) override {
        if (fail_association_delete && name == kFxAssociationValue) return false;
        values.erase(name);
        return true;
    }
    bool RemoveFxKeyIfEmpty(const std::wstring&) override { return true; }
    bool PrepareAttachSecurity(const std::wstring&,
                               const EndpointBaseline& baseline) override {
        return baseline.device_key_security.captured &&
               baseline.fx_key_security.captured;
    }
    bool RestoreAttachSecurity(const std::wstring&,
                               const EndpointBaseline& baseline) override {
        return baseline.device_key_security.captured &&
               baseline.fx_key_security.captured;
    }
    bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&,
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(const std::wstring&, bool,
                            const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
};
class CrashBaselineStore final : public IEndpointBaselineStore {
public:
    std::map<std::wstring, EndpointBaseline> values;
    bool Load(const std::wstring& id, std::optional<EndpointBaseline>* out) override {
        if (!out) return false;
        const auto it = values.find(id);
        if (it == values.end()) out->reset(); else *out = it->second;
        return true;
    }
    bool SaveIfAbsent(const std::wstring& id, const EndpointBaseline& value) override {
        values.emplace(id, value);
        return true;
    }
};
class ActiveEndpoint final : public IEndpointValidator {
public:
    bool IsActiveCaptureEndpoint(const std::wstring&) override { return true; }
};
RegistryValue StringValue(const std::wstring& value) {
    RegistryValue v; v.kind = RegistryValueKind::String; v.string_value = value; return v;
}
RegistryValue MultiValue(std::vector<std::wstring> values) {
    RegistryValue v; v.kind = RegistryValueKind::MultiString;
    v.multi_string_value = std::move(values); return v;
}

bool RegistryKeyExists(const std::wstring& path) {
    HKEY key = nullptr;
    const LONG status = RegOpenKeyExW(
        HKEY_CURRENT_USER, path.c_str(), 0, KEY_QUERY_VALUE, &key);
    if (key) RegCloseKey(key);
    return status == ERROR_SUCCESS;
}

bool Check(bool value, const char* message) {
    if (!value) std::cerr << "FAIL: " << message << "\n";
    return value;
}
std::wstring TempDirectory() {
    wchar_t temp[MAX_PATH]{};
    if (!GetTempPathW(MAX_PATH, temp)) return {};
    GUID id{};
    if (FAILED(CoCreateGuid(&id))) return {};
    wchar_t guid[40]{};
    if (!StringFromGUID2(id, guid, 40)) return {};
    std::wstring path = std::wstring(temp) + L"MicBridgeJournal-" + guid;
    return CreateDirectoryW(path.c_str(), nullptr) ? path : std::wstring{};
}
}

// Integration fixture: production EndpointRecoveryEngine/Executor and the
// durable FileEndpointOperationJournal run together. Only the Registry and
// immutable baseline persistence boundaries are deterministic test adapters.
class RecoveryIntegrationRegistry final : public IEndpointRegistry {
    struct TemporaryState {
        bool exists = false;
        bool populated = false;
        bool published = false;
        bool marker = false;
        std::wstring operation_id;
        std::map<std::wstring, RegistryValue> values;
    };

    static bool SameValue(const RegistryValue& left, const RegistryValue& right) {
        return left.kind == right.kind &&
            left.string_value == right.string_value &&
            left.multi_string_value == right.multi_string_value &&
            left.native_type == right.native_type &&
            left.raw_data == right.raw_data;
    }

    static std::map<std::wstring, RegistryValue> BaselineValues(
        const EndpointBaseline& baseline) {
        std::map<std::wstring, RegistryValue> result;
        for (const auto& node : baseline.registry_tree.fx_properties_keys) {
            if (node.relative_path.empty()) {
                for (const auto& value : node.values)
                    result.emplace(value.name, value.value);
                break;
            }
        }
        return result;
    }

    bool PublishedMatches(const std::wstring& endpoint,
                          const EndpointBaseline& baseline) const {
        const auto found = live_values_.find(endpoint);
        const std::map<std::wstring, RegistryValue> empty;
        const auto& live = found == live_values_.end() ? empty : found->second;
        const auto expected = BaselineValues(baseline);
        if (live.size() != expected.size()) return false;
        for (const auto& item : expected) {
            const auto value = live.find(item.first);
            if (value == live.end() || !SameValue(value->second, item.second))
                return false;
        }
        const auto key = fx_exists_.find(endpoint);
        return key != fx_exists_.end() && key->second;
    }

    bool Populate(const std::wstring& endpoint, const std::wstring& operation_id,
                  const EndpointRegistryTreeSnapshot& baseline) {
        auto found = temporary_.find(endpoint);
        if (found == temporary_.end() || !found->second.exists ||
            !found->second.marker ||
            found->second.operation_id != operation_id || !baseline.captured)
            return false;
        auto& temporary = found->second;
        if (temporary.published) return false;
        std::map<std::wstring, RegistryValue> expected;
        for (const auto& node : baseline.fx_properties_keys) {
            if (!node.relative_path.empty()) continue;
            if (!node.exists || !node.values_captured) return false;
            for (const auto& value : node.values)
                expected.emplace(value.name, value.value);
            break;
        }
        if (!temporary.populated) {
            temporary.values = std::move(expected);
            temporary.populated = true;
            return true;
        }
        if (temporary.values.size() != expected.size()) return false;
        for (const auto& item : expected) {
            const auto value = temporary.values.find(item.first);
            if (value == temporary.values.end() ||
                !SameValue(value->second, item.second)) return false;
        }
        return true;
    }

    bool Publish(const std::wstring& endpoint, const std::wstring& operation_id) {
        auto found = temporary_.find(endpoint);
        if (found == temporary_.end() || !found->second.exists ||
            !found->second.marker ||
            found->second.operation_id != operation_id ||
            !found->second.populated) return false;
        if (fail_publish_once) {
            fail_publish_once = false;
            return false;
        }
        if (found->second.published)
            return fx_exists_[endpoint] &&
                   live_values_[endpoint].size() == found->second.values.size();
        live_values_[endpoint] = found->second.values;
        fx_exists_[endpoint] = true;
        found->second.published = true;
        return true;
    }

    class Lease final : public IEndpointTemporaryKeyLease {
    public:
        Lease(RecoveryIntegrationRegistry& owner, std::wstring endpoint,
              std::wstring operation_id)
            : owner_(owner), endpoint_(std::move(endpoint)),
              operation_id_(std::move(operation_id)) {}
        bool PopulateAndValidate(
            const EndpointRegistryTreeSnapshot& baseline) override {
            const auto found = owner_.temporary_.find(endpoint_);
            if (found != owner_.temporary_.end() && found->second.published) {
                EndpointBaseline published_baseline;
                published_baseline.fx_key_existed = true;
                published_baseline.registry_tree = baseline;
                return owner_.PublishedMatches(endpoint_, published_baseline);
            }
            return owner_.Populate(endpoint_, operation_id_, baseline);
        }
        bool PopulateAndValidate(
            const EndpointBaselineRestoreImage& image) override {
            const auto found = owner_.temporary_.find(endpoint_);
            if (found == owner_.temporary_.end() || !found->second.exists ||
                !found->second.marker ||
                found->second.operation_id != operation_id_ ||
                !image.fx_key_existed || image.fx_key_class.empty() ||
                !image.fx_key_security.captured)
                return false;
            std::map<std::wstring, RegistryValue> expected;
            if (image.association)
                expected.emplace(kFxAssociationValue, *image.association);
            if (image.composite_fx)
                expected.emplace(kCompositeFxValue, *image.composite_fx);
            auto& temporary = found->second;
            if (temporary.published) {
                const auto live = owner_.live_values_.find(endpoint_);
                if (live == owner_.live_values_.end() ||
                    live->second.size() != expected.size()) return false;
                for (const auto& item : expected) {
                    const auto actual = live->second.find(item.first);
                    if (actual == live->second.end() ||
                        !SameValue(actual->second, item.second)) return false;
                }
                return true;
            }
            if (!temporary.populated) {
                temporary.values = std::move(expected);
                temporary.populated = true;
                return true;
            }
            if (temporary.values.size() != expected.size()) return false;
            for (const auto& item : expected) {
                const auto actual = temporary.values.find(item.first);
                if (actual == temporary.values.end() ||
                    !SameValue(actual->second, item.second)) return false;
            }
            return true;
        }
        bool PublishToBaselineKey() override {
            return owner_.Publish(endpoint_, operation_id_);
        }
    private:
        RecoveryIntegrationRegistry& owner_;
        std::wstring endpoint_;
        std::wstring operation_id_;
    };

public:
    bool fail_open_once = false;
    bool fail_publish_once = false;
    int mutation_calls = 0;
    int temporary_create_calls = 0;

    bool FxKeyExists(const std::wstring& endpoint, bool* exists) override {
        if (!exists) return false;
        const auto found = fx_exists_.find(endpoint);
        *exists = found != fx_exists_.end() && found->second;
        return true;
    }
    bool CaptureKeySecurity(const std::wstring& endpoint, bool fx_key,
                            RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot) return false;
        *snapshot = {};
        snapshot->captured = true;
        bool exists = false;
        if (fx_key && !FxKeyExists(endpoint, &exists)) return false;
        if (!fx_key || exists) snapshot->self_relative_descriptor = {0x11, 0x22};
        return true;
    }
    bool CaptureFxRegistryTree(const std::wstring& endpoint,
                               EndpointRegistryTreeSnapshot* snapshot) override {
        if (!snapshot) return false;
        *snapshot = {};
        snapshot->captured = true;
        bool exists = false;
        if (!FxKeyExists(endpoint, &exists)) return false;
        if (exists) {
            RegistryKeyTreeSnapshot root;
            root.exists = true;
            root.values_captured = true;
            root.class_name = L"OriginalFxClass";
            root.security.captured = true;
            root.security.self_relative_descriptor = {0x33, 0x44};
            const auto found = live_values_.find(endpoint);
            if (found != live_values_.end()) {
                for (const auto& value : found->second)
                    root.values.push_back({value.first, value.second});
            }
            snapshot->fx_properties_keys.push_back(std::move(root));
        }
        return true;
    }
    bool CreateBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaselineRestoreImage& image,
        const EndpointOperationIntent& intent) override {
        EndpointBaseline minimal;
        return BuildMinimalEndpointBaseline(image, &minimal) &&
            CreateBaselineTemporaryKey(endpoint, minimal, intent);
    }
    bool CreateBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        const EndpointOperationIntent& intent) override {
        if (endpoint.empty() || intent.endpoint_id != endpoint ||
            intent.operation_id.empty() || !baseline.fx_key_existed ||
            !baseline.registry_tree.captured) return false;
        ++temporary_create_calls;
        auto& temporary = temporary_[endpoint];
        if (temporary.exists)
            return temporary.marker &&
                   temporary.operation_id == intent.operation_id;
        temporary.exists = true;
        temporary.marker = true;
        temporary.operation_id = intent.operation_id;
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
    bool OpenValidatedBaselineTemporaryKey(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        const EndpointOperationIntent& intent,
        std::unique_ptr<IEndpointTemporaryKeyLease>* lease) override {
        if (!lease) return false;
        lease->reset();
        if (fail_open_once) {
            fail_open_once = false;
            return false;
        }
        const auto found = temporary_.find(endpoint);
        if (found == temporary_.end() || !found->second.exists ||
            !found->second.marker ||
            found->second.operation_id != intent.operation_id ||
            intent.endpoint_id != endpoint || !baseline.registry_tree.captured)
            return false;
        *lease = std::make_unique<Lease>(*this, endpoint, intent.operation_id);
        return true;
    }
    bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaselineRestoreImage& image,
        const EndpointOperationIntent& intent) override {
        EndpointBaseline minimal;
        return BuildMinimalEndpointBaseline(image, &minimal) &&
            RemovePublishedBaselineOwnershipMarker(endpoint, minimal, intent);
    }
    bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        const EndpointOperationIntent& intent) override {
        auto found = temporary_.find(endpoint);
        if (found == temporary_.end() || !found->second.published ||
            !found->second.marker ||
            found->second.operation_id != intent.operation_id ||
            !PublishedMatches(endpoint, baseline)) return false;
        found->second.marker = false;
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
    bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring& endpoint, const EndpointBaseline& baseline,
        bool* removed) override {
        if (removed) *removed = false;
        auto found = temporary_.find(endpoint);
        if (found == temporary_.end() || !found->second.marker) return true;
        if (!found->second.published || !PublishedMatches(endpoint, baseline))
            return false;
        found->second.marker = false;
        if (removed) *removed = true;
        return true;
    }
    bool ReadValue(const std::wstring& endpoint, const std::wstring& name,
                   std::optional<RegistryValue>* value) override {
        if (!value) return false;
        const auto endpoint_values = live_values_.find(endpoint);
        if (endpoint_values == live_values_.end()) {
            value->reset();
            return true;
        }
        const auto found = endpoint_values->second.find(name);
        if (found == endpoint_values->second.end()) value->reset();
        else *value = found->second;
        return true;
    }
    bool WriteValue(const std::wstring& endpoint, const std::wstring& name,
                    const RegistryValue& value) override {
        ++mutation_calls;
        live_values_[endpoint][name] = value;
        fx_exists_[endpoint] = true;
        return true;
    }
    bool DeleteValue(const std::wstring& endpoint, const std::wstring& name) override {
        ++mutation_calls;
        live_values_[endpoint].erase(name);
        return true;
    }
    bool RemoveFxKeyIfEmpty(const std::wstring& endpoint) override {
        ++mutation_calls;
        if (!live_values_[endpoint].empty()) return false;
        fx_exists_[endpoint] = false;
        return true;
    }
    bool PrepareAttachSecurity(const std::wstring&,
                               const EndpointBaseline&) override { return true; }
    bool AttachSecurityRestorePending() const noexcept override { return false; }
    bool RestoreAttachSecurity(const std::wstring&,
                               const EndpointBaseline&) override { return true; }
    bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&, const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(const std::wstring&, bool,
                            const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool HasOwnershipMarker(const std::wstring& endpoint) const {
        const auto found = temporary_.find(endpoint);
        return found != temporary_.end() && found->second.marker;
    }
    bool HasPublishedBaseline(const std::wstring& endpoint,
                              const EndpointBaseline& baseline) const {
        return PublishedMatches(endpoint, baseline);
    }
    bool HasPublishedBaseline(const std::wstring& endpoint,
                              const EndpointBaselineRestoreImage& image) const {
        const auto found = live_values_.find(endpoint);
        if (found == live_values_.end() || !fx_exists_.count(endpoint) ||
            !fx_exists_.at(endpoint) || image.fx_key_class != L"OriginalFxClass")
            return false;
        std::map<std::wstring, RegistryValue> expected;
        if (image.association)
            expected.emplace(kFxAssociationValue, *image.association);
        if (image.composite_fx)
            expected.emplace(kCompositeFxValue, *image.composite_fx);
        if (found->second.size() != expected.size()) return false;
        for (const auto& item : expected) {
            const auto value = found->second.find(item.first);
            if (value == found->second.end() || !SameValue(value->second, item.second))
                return false;
        }
        return true;
    }

private:
    std::map<std::wstring, TemporaryState> temporary_;
    std::map<std::wstring, bool> fx_exists_;
    std::map<std::wstring, std::map<std::wstring, RegistryValue>> live_values_;
};

class RecoveryIntegrationBaselineStore final : public IEndpointBaselineStore {
public:
    std::map<std::wstring, EndpointBaseline> values;
    bool Load(const std::wstring& endpoint,
              std::optional<EndpointBaseline>* baseline) override {
        if (!baseline) return false;
        const auto found = values.find(endpoint);
        if (found == values.end()) baseline->reset();
        else *baseline = found->second;
        return true;
    }
    bool SaveIfAbsent(const std::wstring& endpoint,
                      const EndpointBaseline& baseline) override {
        return values.emplace(endpoint, baseline).second;
    }
};

EndpointBaseline MakeRecoveryIntegrationBaseline(bool fx_exists) {
    EndpointBaseline baseline;
    baseline.fx_key_existed = fx_exists;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {0x11, 0x22};
    baseline.fx_key_security.captured = true;
    baseline.fx_values_captured = true;
    baseline.registry_tree.captured = true;
    if (fx_exists) {
        baseline.fx_key_security.self_relative_descriptor = {0x33, 0x44};
        RegistryValue association;
        association.kind = RegistryValueKind::Raw;
        association.native_type = REG_BINARY;
        association.raw_data = {0x11, 0x22};
        baseline.association = association;
        RegistryValue composite;
        composite.kind = RegistryValueKind::Raw;
        composite.native_type = REG_BINARY;
        composite.raw_data = {0x33, 0x44, 0x55};
        baseline.composite_fx = composite;
        RegistryKeyTreeSnapshot root;
        root.exists = true;
        root.values_captured = true;
        root.class_name = L"OriginalFxClass";
    baseline.fx_key_class = root.class_name;
        root.security.captured = true;
        root.security.self_relative_descriptor = {0x33, 0x44};
        RegistryValue vendor;
        vendor.kind = RegistryValueKind::Raw;
        vendor.native_type = REG_BINARY;
        vendor.raw_data = {0xA1, 0xB2, 0xC3};
        root.values.push_back({L"VendorBinary", vendor});
        baseline.registry_tree.fx_properties_keys.push_back(std::move(root));
    }
    return baseline;
}

std::wstring IntegrationEndpoint(unsigned value) {
    wchar_t text[96]{};
    swprintf_s(text, L"{0.0.1.%08X}.{11111111-2222-3333-4444-555555555555}",
               value);
    return text;
}

bool TestProductionRecoveryExecutorKindStageIntegrationMatrix(
    const std::wstring& root_dir) {
    bool ok = true;
    const EndpointOperationKind kinds[] = {
        EndpointOperationKind::Attach, EndpointOperationKind::Detach
    };
    const EndpointOperationStage stages[] = {
        EndpointOperationStage::IntentPersisted,
        EndpointOperationStage::TemporaryKeyCreated,
        EndpointOperationStage::TemporaryKeyValidated,
        EndpointOperationStage::TemporaryKeyPublished,
        EndpointOperationStage::BaselineKeyRestored
    };
    unsigned scenario = 0;
    for (const auto kind : kinds) {
        for (const auto stage : stages) {
            ++scenario;
            const std::wstring dir = root_dir + L"\\RecoveryMatrix" +
                                    std::to_wstring(scenario);
            if (!CreateDirectoryW(dir.c_str(), nullptr)) {
                ok &= Check(false, "create production recovery matrix journal directory");
                continue;
            }
            const std::wstring endpoint = IntegrationEndpoint(0x20u + scenario);
            RecoveryIntegrationRegistry registry;
            RecoveryIntegrationBaselineStore baselines;
            const EndpointBaseline baseline = MakeRecoveryIntegrationBaseline(true);
            EndpointBaselineRestoreImage restore_image;
            ok &= Check(BuildEndpointBaselineRestoreImage(baseline, &restore_image),
                        "derive minimal immutable restore image for Recovery matrix");
            baselines.values.emplace(endpoint, baseline);
            EndpointOperationIntent intent;
            {
                FileEndpointOperationJournal journal(dir);
                ok &= Check(journal.Begin(endpoint, kind, &intent),
                            "persist original typed intent for production recovery matrix");
                if (!ok) continue;

                if (stage >= EndpointOperationStage::TemporaryKeyCreated) {
                    ok &= Check(registry.CreateBaselineTemporaryKey(
                                    endpoint, restore_image, intent),
                                "prepare the original temporary key and marker");
                }
                if (stage >= EndpointOperationStage::TemporaryKeyValidated) {
                    std::unique_ptr<IEndpointTemporaryKeyLease> lease;
                    ok &= Check(registry.OpenValidatedBaselineTemporaryKey(
                                    endpoint, restore_image, intent, &lease) && lease &&
                                lease->PopulateAndValidate(restore_image),
                                "prepare a fully populated temporary baseline");
                }
                if (stage >= EndpointOperationStage::TemporaryKeyPublished) {
                    std::unique_ptr<IEndpointTemporaryKeyLease> lease;
                    ok &= Check(registry.OpenValidatedBaselineTemporaryKey(
                                    endpoint, restore_image, intent, &lease) && lease &&
                                lease->PopulateAndValidate(restore_image) &&
                                lease->PublishToBaselineKey(),
                                "prepare an atomically published baseline key");
                }

                auto current = EndpointOperationStage::IntentPersisted;
                while (current < stage) {
                    const auto next = static_cast<EndpointOperationStage>(
                        static_cast<std::uint32_t>(current) + 1u);
                    ok &= Check(journal.UpdateStage(
                                    endpoint, intent.operation_id, current, next),
                                "persist the requested durable recovery stage");
                    current = next;
                }
            }

            // Every recovery call uses fresh production Journal/Engine objects,
            // modeling process restart at each durable boundary.
            bool injected_retry = false;
            if (kind == EndpointOperationKind::Attach &&
                stage == EndpointOperationStage::TemporaryKeyValidated)
                registry.fail_publish_once = true;
            bool completed = false;
            for (unsigned attempt = 0; attempt < 7; ++attempt) {
                FileEndpointOperationJournal restarted_journal(dir);
                EndpointRecoveryEngine recovery(registry, baselines, &restarted_journal);
                BindingResult failure = BindingResult::Success;
                const RecoveryResult result =
                    recovery.RecoverPendingOperation(endpoint, &failure);
                std::vector<EndpointOperationIntent> pending;
                ok &= Check(restarted_journal.LoadPendingRecords(&pending),
                            "reload typed Journal after a recovery attempt");
                if (result == RecoveryResult::Failed &&
                    kind == EndpointOperationKind::Attach &&
                    stage == EndpointOperationStage::TemporaryKeyValidated &&
                    !injected_retry) {
                    injected_retry = true;
                    ok &= Check(pending.size() == 1 &&
                                pending.front().operation_id == intent.operation_id &&
                                pending.front().kind == kind &&
                                pending.front().stage ==
                                    EndpointOperationStage::TemporaryKeyValidated,
                                "failed publish retains the exact original OperationId and stage");
                    continue;
                }
                if (result == RecoveryResult::Failed) {
                    std::cerr << "RECOVERY_MATRIX_DIAGNOSTIC scenario=" << scenario
                              << " kind=" << static_cast<unsigned>(kind)
                              << " stage=" << static_cast<unsigned>(stage)
                              << " failure=" << static_cast<unsigned>(failure)
                              << " pending_count=" << pending.size();
                    if (!pending.empty())
                        std::cerr << " pending_kind="
                                  << static_cast<unsigned>(pending.front().kind)
                                  << " pending_stage="
                                  << static_cast<unsigned>(pending.front().stage)
                                  << " operation_matches="
                                  << (pending.front().operation_id == intent.operation_id);
                    std::cerr << " marker=" << registry.HasOwnershipMarker(endpoint)
                              << " published=" << registry.HasPublishedBaseline(endpoint, restore_image)
                              << std::endl;
                    ok &= Check(false, "production recovery matrix operation succeeds or retries");
                    break;
                }
                if (pending.empty()) {
                    completed = result == RecoveryResult::Recovered;
                    break;
                }
                ok &= Check(result == RecoveryResult::Recovered &&
                            pending.size() == 1 &&
                            pending.front().operation_id == intent.operation_id &&
                            pending.front().kind == kind,
                            "each durable transition retains the original typed operation identity");
            }
            ok &= Check(completed, "production recovery matrix reaches durable completion");
            ok &= Check(!registry.HasOwnershipMarker(endpoint),
                        "completed recovery removes only its operation marker");
            EndpointBaselineRestoreImage expected_image;
            const bool image_ready =
                BuildEndpointBaselineRestoreImage(baseline, &expected_image);
            ok &= Check(image_ready &&
                        registry.HasPublishedBaseline(endpoint, expected_image),
                        "completed recovery restores only managed raw values and root identity, without replaying vendor values");
            FileEndpointOperationJournal final_journal(dir);
            std::vector<EndpointOperationIntent> remaining;
            ok &= Check(final_journal.LoadPendingRecords(&remaining) && remaining.empty(),
                        "completed recovery leaves no pending durable operation");
            RemoveDirectoryW(dir.c_str());
        }
    }
    return ok;
}

bool TestProductionRecoveryInventoryMultipleAndCorruptRecords(
    const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring multiple_dir = root_dir + L"\\RecoveryMultiple";
    if (!CreateDirectoryW(multiple_dir.c_str(), nullptr))
        return Check(false, "create multi-record production recovery directory");
    RecoveryIntegrationRegistry registry;
    RecoveryIntegrationBaselineStore baselines;
    const std::wstring first = IntegrationEndpoint(0x40);
    const std::wstring second = IntegrationEndpoint(0x41);
    baselines.values.emplace(first, MakeRecoveryIntegrationBaseline(false));
    baselines.values.emplace(second, MakeRecoveryIntegrationBaseline(false));
    {
        FileEndpointOperationJournal journal(multiple_dir);
        EndpointOperationIntent first_intent, second_intent;
        ok &= Check(journal.Begin(first, EndpointOperationKind::Attach, &first_intent),
                    "persist first independent pending operation");
        ok &= Check(journal.Begin(second, EndpointOperationKind::Detach, &second_intent),
                    "persist second independent pending operation");
        EndpointRecoveryEngine recovery(registry, baselines, &journal);
        BindingResult failure = BindingResult::BaselineFailure;
        const bool recovered_all = recovery.RecoverAllPending(&failure);
        if (!recovered_all || failure != BindingResult::Success)
            std::cerr << "RECOVERY_MULTI_DIAGNOSTIC recovered=" << recovered_all
                      << " failure=" << static_cast<unsigned>(failure) << std::endl;
        ok &= Check(recovered_all && failure == BindingResult::Success,
                    "production recovery consumes a complete multi-record inventory");
        std::vector<EndpointOperationIntent> remaining;
        ok &= Check(journal.LoadPendingRecords(&remaining) && remaining.empty(),
                    "all original multi-record intents complete without replacement operations");
    }
    RemoveDirectoryW(multiple_dir.c_str());

    const std::wstring corrupt_dir = root_dir + L"\\RecoveryCorruptInventory";
    if (!CreateDirectoryW(corrupt_dir.c_str(), nullptr))
        return Check(false, "create corrupt-inventory production recovery directory");
    const std::wstring valid_endpoint = IntegrationEndpoint(0x42);
    RecoveryIntegrationRegistry corrupt_registry;
    RecoveryIntegrationBaselineStore corrupt_baselines;
    corrupt_baselines.values.emplace(
        valid_endpoint, MakeRecoveryIntegrationBaseline(false));
    const std::wstring corrupt_path = corrupt_dir + L"\\corrupt.mbtxn";
    {
        FileEndpointOperationJournal journal(corrupt_dir);
        EndpointOperationIntent intent;
        ok &= Check(journal.Begin(valid_endpoint, EndpointOperationKind::Attach, &intent),
                    "persist valid operation alongside corrupt inventory entry");
        HANDLE file = CreateFileW(corrupt_path.c_str(), GENERIC_WRITE, 0, nullptr,
                                  CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
        ok &= Check(file != INVALID_HANDLE_VALUE,
                    "create corrupt second Journal entry");
        if (file != INVALID_HANDLE_VALUE) {
            const char invalid[] = "not-a-valid-MBJNL002-record";
            DWORD written = 0;
            ok &= Check(WriteFile(file, invalid, sizeof(invalid), &written, nullptr) &&
                        written == sizeof(invalid),
                        "write corrupt second Journal entry");
            FlushFileBuffers(file);
            CloseHandle(file);
        }
        EndpointRecoveryEngine recovery(corrupt_registry, corrupt_baselines, &journal);
        ok &= Check(!recovery.RecoverAllPending(),
                    "one corrupt record blocks the entire production recovery inventory");
        ok &= Check(corrupt_registry.mutation_calls == 0,
                    "corrupt inventory is rejected before any Registry value mutation");
        std::vector<EndpointOperationIntent> remaining;
        ok &= Check(!journal.LoadPendingRecords(&remaining),
                    "corrupt record remains a load failure rather than being skipped");
        ok &= Check(GetFileAttributesW(corrupt_path.c_str()) != INVALID_FILE_ATTRIBUTES,
                    "corrupt Journal evidence is retained for diagnosis");
        DeleteFileW(corrupt_path.c_str());
    }
    RemoveDirectoryW(corrupt_dir.c_str());
    return ok;
}

bool TestInterruptedAttachRecoveryPreservesVendorChain(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\RecoveryCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        ok &= Check(false, "create isolated recovery test directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.00000002}.{11111111-2222-3333-4444-555555555555}";
    CrashRegistry registry;
    CrashBaselineStore baselines;
    ActiveEndpoint validator;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-A}", L"{VENDOR-B}"});
    {
        FileEndpointOperationJournal journal(dir);
        EndpointBindingManager manager(registry, baselines, validator, &journal);
        registry.fail_composite = true;
        registry.fail_association_delete = true;
        const auto result = manager.Attach(endpoint);
        ok &= Check(result == BindingResult::RegistryFailure,
              "attach failure after association mutation is reported");
        ok &= Check(registry.values.find(kFxAssociationValue) != registry.values.end(),
              "failed rollback leaves a partial association for recovery test");
    }
    {
        // Simulate a fresh process: transient registry faults from the
        // failed operation are no longer active after restart.
        registry.fail_composite = false;
        registry.fail_association_delete = false;

        // Simulate another audio component making legitimate changes while
        // MicBridge is down. Recovery must not overwrite its association or
        // remove newly added third-party APO entries.
        registry.values[kFxAssociationValue] =
            StringValue(L"{99999999-8888-7777-6666-555555555555}");
        registry.values[kCompositeFxValue] =
            MultiValue({L"{VENDOR-A}", L"{VENDOR-B}", L"{VENDOR-C}"});

        // New journal and manager objects model a fresh process after a crash.
        FileEndpointOperationJournal restarted_journal(dir);
        EndpointBindingManager restarted(registry, baselines, validator, &restarted_journal);
        std::vector<std::wstring> pending;
        ok &= Check(restarted_journal.LoadPending(&pending) && pending.size() == 1,
              "interrupted attach is discovered at startup");
        ok &= Check(restarted.Detach(endpoint) == BindingResult::Success,
              "startup recovery detaches interrupted attach");
        const auto association = registry.values.find(kFxAssociationValue);
        ok &= Check(association != registry.values.end() &&
              association->second.kind == RegistryValueKind::String &&
              association->second.string_value == L"{99999999-8888-7777-6666-555555555555}",
              "recovery does not overwrite association changed by another component");
        const auto it = registry.values.find(kCompositeFxValue);
        ok &= Check(it != registry.values.end() &&
              it->second.multi_string_value ==
                  std::vector<std::wstring>{L"{VENDOR-A}", L"{VENDOR-B}", L"{VENDOR-C}"},
              "recovery preserves all current third-party APO entries");
        ok &= Check(restarted_journal.LoadPending(&pending) && pending.empty(),
              "successful recovery clears durable journal");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}
bool TestFailedRecoveryKeepsJournalForRetry(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\RetryCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        Check(false, "create isolated retry test directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.00000003}.{11111111-2222-3333-4444-555555555555}";
    CrashRegistry registry;
    CrashBaselineStore baselines;
    ActiveEndpoint validator;
    registry.values[kCompositeFxValue] = MultiValue({L"{VENDOR-RETRY}"});
    {
        FileEndpointOperationJournal journal(dir);
        EndpointBindingManager manager(registry, baselines, validator, &journal);
        registry.fail_composite = true;
        registry.fail_association_delete = true;
        ok &= Check(manager.Attach(endpoint) == BindingResult::RegistryFailure,
                    "create interrupted attach with failed rollback");
        registry.fail_composite = false;
        registry.fail_association_delete = false;
    }
    {
        FileEndpointOperationJournal restarted_journal(dir);
        EndpointBindingManager restarted(registry, baselines, validator, &restarted_journal);
        registry.fail_association_delete = true;
        ok &= Check(restarted.Detach(endpoint) == BindingResult::RegistryFailure,
                    "recovery reports a temporary registry restore failure");
        std::vector<std::wstring> pending;
        ok &= Check(restarted_journal.LoadPending(&pending) && pending.size() == 1,
                    "failed recovery retains durable journal for retry");
        registry.fail_association_delete = false;
        ok &= Check(restarted.Detach(endpoint) == BindingResult::Success,
                    "subsequent recovery retry succeeds");
        ok &= Check(restarted_journal.LoadPending(&pending) && pending.empty(),
                    "successful retry clears durable journal");
        ok &= Check(registry.values.find(kFxAssociationValue) == registry.values.end(),
                    "successful retry restores original association absence");
        const auto chain = registry.values.find(kCompositeFxValue);
        ok &= Check(chain != registry.values.end() &&
                    chain->second.multi_string_value == std::vector<std::wstring>{L"{VENDOR-RETRY}"},
                    "successful retry preserves third-party APO chain");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}

bool TestDetachRollbackAndRetryAfterSecondRegistryWrite(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\DetachRetryCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        ok &= Check(false, "create isolated detach retry directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.00000004}.{11111111-2222-3333-4444-555555555555}";
    CrashRegistry registry;
    CrashBaselineStore baselines;
    ActiveEndpoint validator;
    registry.values[kCompositeFxValue] =
        MultiValue({L"{VENDOR-DETACH-A}", L"{VENDOR-DETACH-B}"});
    {
        FileEndpointOperationJournal journal(dir);
        EndpointBindingManager manager(registry, baselines, validator, &journal);
        const BindingResult attach_result = manager.Attach(endpoint);
        if (attach_result != BindingResult::Success) {
            std::vector<EndpointOperationIntent> attach_pending;
            const bool pending_read = journal.LoadPendingRecords(&attach_pending);
            std::cerr << "DEBUG detach-retry initial attach result="
                      << static_cast<int>(attach_result)
                      << " pending_read=" << pending_read
                      << " pending_count=" << attach_pending.size()
                      << " baseline_count=" << baselines.values.size()
                      << " composite_count=" << registry.values.size()
                      << "\\n";
        }
        ok &= Check(attach_result == BindingResult::Success,
                    "attach endpoint before detach rollback scenario");
        const auto attached = registry.values.find(kCompositeFxValue);
        ok &= Check(attached != registry.values.end() &&
                    attached->second.multi_string_value.size() == 3 &&
                    attached->second.multi_string_value.back() == kMicBridgeClsid,
                    "attach adds only MicBridge CLSID to vendor chain");
        registry.fail_association_delete = true;
        ok &= Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
                    "detach reports failure when second registry mutation fails");
        const auto rolled_back = registry.values.find(kCompositeFxValue);
        ok &= Check(rolled_back != registry.values.end() &&
                    rolled_back->second.multi_string_value.size() == 3 &&
                    rolled_back->second.multi_string_value.back() == kMicBridgeClsid,
                    "detach rollback restores pre-detach CompositeFX after association failure");
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1,
                    "failed two-stage detach keeps durable recovery intent");

        registry.fail_association_delete = false;
        ok &= Check(manager.Detach(endpoint) == BindingResult::Success,
                    "detach retry succeeds after transient association failure");
        const auto detached = registry.values.find(kCompositeFxValue);
        ok &= Check(detached != registry.values.end() &&
                    detached->second.multi_string_value ==
                        std::vector<std::wstring>{L"{VENDOR-DETACH-A}", L"{VENDOR-DETACH-B}"},
                    "successful detach removes MicBridge while preserving vendor APO order");
        ok &= Check(registry.values.find(kFxAssociationValue) == registry.values.end(),
                    "successful detach restores original association absence");
        ok &= Check(journal.LoadPending(&pending) && pending.empty(),
                    "successful detach retry clears journal");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}

bool TestInterruptedDetachRecoveryAfterCompositeWrite(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\InterruptedDetachCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        ok &= Check(false, "create interrupted detach test directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.00000005}.{11111111-2222-3333-4444-555555555555}";
    CrashRegistry registry;
    CrashBaselineStore baselines;
    ActiveEndpoint validator;
    registry.values[kCompositeFxValue] =
        MultiValue({L"{VENDOR-DETACH-CRASH}"});
    {
        FileEndpointOperationJournal journal(dir);
        EndpointBindingManager manager(registry, baselines, validator, &journal);
        ok &= Check(manager.Attach(endpoint) == BindingResult::Success,
                    "attach endpoint before interrupted detach");
        // Attach made the first CompositeFX write. During detach, let the
        // desired removal write succeed, then fail its rollback write.
        registry.fail_composite_write_number = registry.composite_write_count + 2;
        registry.fail_association_delete = true;
        ok &= Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
                    "detach reports failure after CompositeFX write and failed rollback");
        const auto chain = registry.values.find(kCompositeFxValue);
        ok &= Check(chain != registry.values.end() &&
                    chain->second.multi_string_value ==
                        std::vector<std::wstring>{L"{VENDOR-DETACH-CRASH}"},
                    "simulated crash leaves CompositeFX restored without MicBridge");
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1,
                    "interrupted detach retains journal");
    }
    {
        // A fresh process retries from the saved baseline, without assuming
        // that the first process completed either Registry mutation.
        registry.fail_composite_write_number = -1;
        registry.fail_association_delete = false;
        FileEndpointOperationJournal restarted_journal(dir);
        EndpointBindingManager restarted(registry, baselines, validator,
                                         &restarted_journal);
        std::vector<std::wstring> pending;
        ok &= Check(restarted_journal.LoadPending(&pending) && pending.size() == 1,
                    "restart discovers interrupted detach");
        ok &= Check(restarted.Detach(endpoint) == BindingResult::Success,
                    "restart completes interrupted detach");
        const auto chain = registry.values.find(kCompositeFxValue);
        ok &= Check(chain != registry.values.end() &&
                    chain->second.multi_string_value ==
                        std::vector<std::wstring>{L"{VENDOR-DETACH-CRASH}"},
                    "recovery keeps third-party APO after interrupted detach");
        ok &= Check(registry.values.find(kFxAssociationValue) == registry.values.end(),
                    "recovery restores original association absence");
        ok &= Check(restarted_journal.LoadPending(&pending) && pending.empty(),
                    "completed interrupted detach clears journal");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}


class FaultInjectedAclStore {
public:
    std::vector<std::uint8_t> live_descriptor;
    enum class FailurePoint { None, AfterOwner, AfterDacl, AfterDescriptorApplied };
    FailurePoint failure_once = FailurePoint::None;
    unsigned int apply_count = 0;

    bool ApplyComplete(const std::vector<std::uint8_t>& baseline_descriptor) {
        ++apply_count;
        // Partial byte sequences represent interrupted writes in this test
        // double only; production descriptors remain opaque and untouched.
        live_descriptor = {0x10}; // Owner stage
        if (failure_once == FailurePoint::AfterOwner) {
            failure_once = FailurePoint::None;
            return false;
        }
        live_descriptor = {0x10, 0x20}; // Group/DACL stage in progress
        if (failure_once == FailurePoint::AfterDacl) {
            failure_once = FailurePoint::None;
            return false;
        }
        live_descriptor = baseline_descriptor;
        if (failure_once == FailurePoint::AfterDescriptorApplied) {
            failure_once = FailurePoint::None;
            return false; // Full ACL side effect occurred; journal is still pending.
        }
        return true;
    }

    bool Matches(const std::vector<std::uint8_t>& baseline_descriptor) const {
        return live_descriptor == baseline_descriptor;
    }
};

// Test-only orchestration model. It deliberately does not call the Windows
// Registry adapter or production Attach/Detach/Recovery code.
bool SimulateAclRecovery(FileEndpointOperationJournal& journal,
                         const std::wstring& endpoint,
                         const EndpointBaseline& baseline,
                         bool live_fx_key_exists,
                         FaultInjectedAclStore& acl_store) {
    std::vector<EndpointOperationIntent> pending;
    if (!journal.LoadPendingRecords(&pending) || pending.size() != 1 ||
        pending.front().endpoint_id != endpoint ||
        pending.front().operation_id.empty()) return false;
    const std::wstring operation_id = pending.front().operation_id;

    const auto target = DetermineAclRestoreTarget(baseline, live_fx_key_exists);
    const std::vector<std::uint8_t>* descriptor = nullptr;
    if (target == AclRestoreTarget::EndpointKey)
        descriptor = &baseline.device_key_security.self_relative_descriptor;
    else if (target == AclRestoreTarget::FxPropertiesKey)
        descriptor = &baseline.fx_key_security.self_relative_descriptor;
    else
        return false;
    if (!descriptor || descriptor->empty()) return false;

    if (!acl_store.ApplyComplete(*descriptor)) return false;
    if (!acl_store.Matches(*descriptor)) return false;
    return journal.Complete(endpoint, operation_id,
                            pending.front().kind, pending.front().stage);
}

bool TestSimulatedAclRecoveryRetriesAfterOwnerInterruption(
    const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\AclOwnerFaultCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        ok &= Check(false, "create isolated ACL owner-fault directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.00000006}.{11111111-2222-3333-4444-555555555555}";
    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {0x10, 0x11, 0x12};
    baseline.fx_key_security.captured = true; // Captured absence of original FxProperties.
    FaultInjectedAclStore acl_store;
    {
        FileEndpointOperationJournal journal(dir);
        EndpointOperationIntent intent;
        ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Detach, &intent),
                    "persist typed intent before simulated ACL recovery");
        acl_store.failure_once = FaultInjectedAclStore::FailurePoint::AfterOwner;
        ok &= Check(!SimulateAclRecovery(journal, endpoint, baseline, true, acl_store),
                    "owner-stage interruption stops simulated ACL recovery");
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1,
                    "owner-stage interruption retains durable journal");
        ok &= Check(SimulateAclRecovery(journal, endpoint, baseline, true, acl_store),
                    "retry reapplies the complete baseline descriptor");
        ok &= Check(acl_store.Matches(baseline.device_key_security.self_relative_descriptor),
                    "retry verifies the exact opaque endpoint descriptor from baseline");
        ok &= Check(journal.LoadPending(&pending) && pending.empty(),
                    "journal clears only after simulated ACL postcondition succeeds");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}

bool TestSimulatedAclRecoveryRetriesAfterDaclInterruption(
    const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\AclDaclFaultCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        ok &= Check(false, "create isolated ACL DACL-fault directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.00000007}.{11111111-2222-3333-4444-555555555555}";
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {0x01};
    baseline.fx_key_security.captured = true;
    baseline.fx_key_security.self_relative_descriptor = {0x20, 0x21, 0x22};
    FaultInjectedAclStore acl_store;
    {
        FileEndpointOperationJournal journal(dir);
        EndpointOperationIntent intent;
        ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Detach, &intent),
                    "persist typed intent before simulated FxProperties ACL recovery");
        acl_store.failure_once = FaultInjectedAclStore::FailurePoint::AfterDacl;
        ok &= Check(!SimulateAclRecovery(journal, endpoint, baseline, true, acl_store),
                    "DACL-stage interruption leaves recovery pending");
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1,
                    "DACL-stage interruption retains durable journal");
        ok &= Check(SimulateAclRecovery(journal, endpoint, baseline, true, acl_store),
                    "recovery after DACL-stage interruption is repeatable");
        ok &= Check(acl_store.Matches(baseline.fx_key_security.self_relative_descriptor),
                    "repeat recovery leaves the exact FxProperties descriptor from baseline");
        ok &= Check(journal.LoadPending(&pending) && pending.empty(),
                    "DACL-stage recovery clears journal after verification");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}


bool TestSimulatedAclRecoveryAfterAclAppliedBeforeJournalCompletion(
    const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\AclAppliedBeforeJournalCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) {
        ok &= Check(false, "create isolated ACL-applied directory");
        return false;
    }
    const std::wstring endpoint =
        L"{0.0.1.0000000B}.{11111111-2222-3333-4444-555555555555}";
    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {0x51, 0x52, 0x53};
    baseline.fx_key_security.captured = true;
    FaultInjectedAclStore acl_store;
    {
        FileEndpointOperationJournal journal(dir);
        EndpointOperationIntent intent;
        ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Detach, &intent),
                    "persist typed intent before ACL-applied interruption");
        acl_store.failure_once =
            FaultInjectedAclStore::FailurePoint::AfterDescriptorApplied;
        ok &= Check(!SimulateAclRecovery(journal, endpoint, baseline, true, acl_store),
                    "interruption after full ACL application prevents journal completion");
        ok &= Check(acl_store.Matches(
                        baseline.device_key_security.self_relative_descriptor),
                    "full ACL side effect remains in place after interruption");
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1,
                    "journal remains pending after ACL application but before completion");
        ok &= Check(SimulateAclRecovery(journal, endpoint, baseline, true, acl_store),
                    "recovery safely reapplies an already-applied ACL descriptor");
        ok &= Check(acl_store.Matches(
                        baseline.device_key_security.self_relative_descriptor),
                    "repeated application preserves the exact baseline descriptor");
        ok &= Check(acl_store.apply_count == 2,
                    "recovery performed one initial application and one retry");
        ok &= Check(journal.LoadPending(&pending) && pending.empty(),
                    "journal clears only after the retried ACL postcondition succeeds");
    }
    RemoveDirectoryW(dir.c_str());
    return ok;
}

bool TestSimulatedAclRecoveryFailsClosedAndRetainsJournal(
    const std::wstring& root_dir) {
    bool ok = true;
    struct Scenario {
        const wchar_t* directory;
        const wchar_t* endpoint;
        EndpointBaseline baseline;
        bool live_fx_exists;
        const char* description;
    };

    Scenario scenarios[3]{};
    scenarios[0].directory = L"\\AclLegacyBaselineCase";
    scenarios[0].endpoint =
        L"{0.0.1.00000008}.{11111111-2222-3333-4444-555555555555}";
    // Both snapshots absent models MBEPB001: there is no ACL to invent.
    scenarios[1].directory = L"\\AclOriginalFxMissingCase";
    scenarios[1].endpoint =
        L"{0.0.1.00000009}.{11111111-2222-3333-4444-555555555555}";
    scenarios[1].baseline.fx_key_existed = true;
    scenarios[1].baseline.device_key_security.captured = true;
    scenarios[1].baseline.device_key_security.self_relative_descriptor = {0x41};
    scenarios[1].baseline.fx_key_security.captured = true;
    scenarios[1].baseline.fx_key_security.self_relative_descriptor = {0x42};
    scenarios[2].directory = L"\\AclInvalidBaselineCase";
    scenarios[2].endpoint =
        L"{0.0.1.0000000A}.{11111111-2222-3333-4444-555555555555}";
    scenarios[2].baseline.fx_key_existed = false;
    // Missing endpoint snapshot with a captured child snapshot is inconsistent.
    scenarios[2].baseline.fx_key_security.captured = true;
    scenarios[2].baseline.fx_key_security.self_relative_descriptor.clear();

    for (auto& scenario : scenarios) {
        const std::wstring dir = root_dir + scenario.directory;
        if (!CreateDirectoryW(dir.c_str(), nullptr)) {
            ok &= Check(false, "create isolated fail-closed ACL directory");
            continue;
        }
        {
            FileEndpointOperationJournal journal(dir);
            FaultInjectedAclStore acl_store;
            ok &= Check(journal.Begin(scenario.endpoint),
                        "persist intent for fail-closed ACL scenario");
            ok &= Check(!SimulateAclRecovery(journal, scenario.endpoint,
                                             scenario.baseline,
                                             scenario.live_fx_exists, acl_store),
                        "invalid or unavailable ACL target is rejected");
            ok &= Check(acl_store.live_descriptor.empty(),
                        "rejected ACL target performs no simulated security write");
            std::vector<std::wstring> pending;
            ok &= Check(journal.LoadPending(&pending) && pending.size() == 1 &&
                        pending.front() == scenario.endpoint,
                        "fail-closed ACL recovery retains its journal for later handling");
        }
        RemoveDirectoryW(dir.c_str());
    }
    return ok;
}


bool TestBaselineFinalizeOrderSurvivesRestartBeforeOrphanMarkerCleanup(
    const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\BaselineFinalizeOrderCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr))
        return Check(false, "create baseline-finalization journal directory");
    const std::wstring base =
        L"Software\\MicBridgeAPO.JournalFinalizeTest\\" + std::to_wstring(GetCurrentProcessId());
    const std::wstring endpoint =
        L"{0.0.1.0000000E}.{11111111-2222-3333-4444-555555555555}";
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    const std::wstring original_class = L"WindowsOriginalFxClass";
    EndpointOperationIntent intent;
    {
        FileEndpointOperationJournal journal(dir);
        ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Detach, &intent),
                    "persist detach intent before registry publication");
        const std::wstring temporary = base + L"\\MBAPO-Txn-" + intent.operation_id;
        ok &= Check(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
                        HKEY_CURRENT_USER, temporary, marker, endpoint,
                        intent.operation_id, original_class, nullptr) == ERROR_SUCCESS,
                    "create baseline-class temporary key and independent ownership marker");
        ok &= Check(micbridge::platform::windows::PublishTemporaryKeyWithClassForOperation(
                        HKEY_CURRENT_USER, temporary, target, marker, endpoint,
                        intent.operation_id, original_class, nullptr) == ERROR_SUCCESS,
                    "publish verified baseline key while marker remains present");
        HKEY target_key = nullptr;
        ok &= Check(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
                        KEY_SET_VALUE, &target_key) == ERROR_SUCCESS,
                    "open published baseline key for preservation sentinel");
        const BYTE sentinel[] = {0xA1, 0xB2, 0xC3};
        if (target_key) {
            ok &= Check(RegSetValueExW(target_key, L"OriginalValue", 0, REG_BINARY,
                            sentinel, sizeof(sentinel)) == ERROR_SUCCESS,
                        "write baseline sentinel before finalization");
            RegCloseKey(target_key);
        }
        ok &= Check(journal.UpdateStage(endpoint, intent.operation_id,
                        EndpointOperationStage::IntentPersisted,
                        EndpointOperationStage::TemporaryKeyCreated),
                    "persist temporary-key-created stage before publication");
        ok &= Check(journal.UpdateStage(endpoint, intent.operation_id,
                        EndpointOperationStage::TemporaryKeyCreated,
                        EndpointOperationStage::TemporaryKeyValidated),
                    "persist validated temporary-key stage before publication");
        ok &= Check(journal.UpdateStage(endpoint, intent.operation_id,
                        EndpointOperationStage::TemporaryKeyValidated,
                        EndpointOperationStage::TemporaryKeyPublished),
                    "persist published baseline stage before final restoration");
        ok &= Check(journal.UpdateStage(endpoint, intent.operation_id,
                        EndpointOperationStage::TemporaryKeyPublished,
                        EndpointOperationStage::BaselineKeyRestored),
                    "persist BaselineKeyRestored while ownership marker still exists");
        std::vector<EndpointOperationIntent> pending;
        ok &= Check(journal.LoadPendingRecords(&pending) && pending.size() == 1 &&
                        pending.front().stage == EndpointOperationStage::BaselineKeyRestored,
                    "crash boundary retains pending journal and marker together");
    }
    {
        FileEndpointOperationJournal restarted(dir);
        std::vector<EndpointOperationIntent> pending;
        ok &= Check(restarted.LoadPendingRecords(&pending) && pending.size() == 1 &&
                        pending.front().operation_id == intent.operation_id &&
                        pending.front().stage == EndpointOperationStage::BaselineKeyRestored,
                    "restart recovers the exact completed-baseline stage");
        ok &= Check(RegistryKeyExists(target) && RegistryKeyExists(marker),
                    "restart before Journal completion leaves target and marker intact");
        const bool typed_completed = restarted.Complete(
            endpoint, intent.operation_id, pending.front().kind, pending.front().stage);
        if (!typed_completed)
            std::cerr << "JOURNAL_TYPED_COMPLETE_DIAGNOSTIC win32="
                      << GetLastError() << " stage="
                      << static_cast<unsigned>(pending.front().stage)
                      << " kind=" << static_cast<unsigned>(pending.front().kind)
                      << std::endl;
        ok &= Check(typed_completed,
                    "Journal completion uses the exact persisted kind and stage before temporary marker removal");
    }
    {
        FileEndpointOperationJournal after_complete(dir);
        std::vector<EndpointOperationIntent> pending;
        ok &= Check(after_complete.LoadPendingRecords(&pending) && pending.empty(),
                    "restart after completion has no pending Journal record");
        ok &= Check(RegistryKeyExists(target) && RegistryKeyExists(marker),
                    "orphan marker may remain while published baseline stays untouched");
        ok &= Check(micbridge::platform::windows::RemoveOrphanOwnershipMarkerForOperation(
                        HKEY_CURRENT_USER, marker, endpoint, intent.operation_id) == ERROR_SUCCESS,
                    "restart cleanup removes only the validated orphan marker");
        ok &= Check(RegistryKeyExists(target) && !RegistryKeyExists(marker),
                    "orphan cleanup preserves FxProperties and removes only its marker");
        HKEY target_key = nullptr;
        ok &= Check(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
                        KEY_QUERY_VALUE, &target_key) == ERROR_SUCCESS,
                    "reopen published baseline after orphan cleanup");
        if (target_key) {
            BYTE observed[3]{};
            DWORD type = 0, bytes = sizeof(observed);
            ok &= Check(RegQueryValueExW(target_key, L"OriginalValue", nullptr,
                            &type, observed, &bytes) == ERROR_SUCCESS &&
                            type == REG_BINARY && bytes == sizeof(observed) &&
                            observed[0] == 0xA1 && observed[1] == 0xB2 &&
                            observed[2] == 0xC3,
                        "orphan cleanup leaves original baseline bytes unchanged");
            RegCloseKey(target_key);
        }
    }
    RegDeleteTreeW(HKEY_CURRENT_USER, base.c_str());
    RemoveDirectoryW(dir.c_str());
    return ok;
}

bool TestJournalOperationIdentityAndAtomicStageUpdates(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\TypedJournalCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) return Check(false, "create typed journal directory");
    const std::wstring endpoint =
        L"{0.0.1.0000000C}.{11111111-2222-3333-4444-555555555555}";
    FileEndpointOperationJournal journal(dir);
    micbridge::device::EndpointOperationIntent first;
    ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Attach, &first),
                "typed attach intent is durably created");
    ok &= Check(first.endpoint_id == endpoint && !first.operation_id.empty() &&
                first.temporary_key_name == L"MBAPO-Txn-" + first.operation_id &&
                first.kind == EndpointOperationKind::Attach &&
                first.stage == EndpointOperationStage::IntentPersisted,
                "intent persists operation identity, kind, stage and deterministic temporary key name");
    micbridge::device::EndpointOperationIntent resumed;
    ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Attach, &resumed) &&
                resumed.operation_id == first.operation_id &&
                resumed.temporary_key_name == first.temporary_key_name,
                "repeated Begin resumes the exact persisted operation identity");
    ok &= Check(!journal.Begin(endpoint, EndpointOperationKind::Detach, nullptr),
                "different operation kind cannot replace an existing pending intent");
    ok &= Check(journal.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::IntentPersisted,
                EndpointOperationStage::TemporaryKeyCreated),
                "journal stage update atomically publishes the next stage");
    ok &= Check(!journal.UpdateStage(endpoint, L"{00000000-0000-0000-0000-000000000000}",
                EndpointOperationStage::TemporaryKeyCreated,
                EndpointOperationStage::TemporaryKeyValidated),
                "stage update rejects a mismatched operation identity");
    ok &= Check(!journal.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::TemporaryKeyCreated,
                EndpointOperationStage::IntentPersisted),
                "stage update rejects a regression and keeps the last durable stage");
    std::vector<micbridge::device::EndpointOperationIntent> records;
    ok &= Check(journal.LoadPendingRecords(&records) && records.size() == 1 &&
                records.front().operation_id == first.operation_id &&
                records.front().stage == EndpointOperationStage::TemporaryKeyCreated,
                "reloaded record retains identity and last successfully published stage");
    FileEndpointOperationJournal restarted(dir);
    records.clear();
    ok &= Check(restarted.LoadPendingRecords(&records) && records.size() == 1 &&
                records.front().operation_id == first.operation_id &&
                records.front().temporary_key_name == first.temporary_key_name,
                "operation identity survives journal object restart");
    ok &= Check(restarted.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::TemporaryKeyCreated,
                EndpointOperationStage::TemporaryKeyValidated),
                "journal durably records validated temporary baseline");
    ok &= Check(restarted.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::TemporaryKeyValidated,
                EndpointOperationStage::TemporaryKeyPublished),
                "journal durably records atomic publication");
    ok &= Check(restarted.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::TemporaryKeyPublished,
                EndpointOperationStage::BaselineKeyRestored),
                "journal durably records baseline-key restoration while marker is retained");
    records.clear();
    ok &= Check(restarted.LoadPendingRecords(&records) && records.size() == 1 &&
                records.front().stage == EndpointOperationStage::BaselineKeyRestored,
                "baseline-key-restored stage survives process restart");
    ok &= Check(!restarted.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::TemporaryKeyCreated,
                EndpointOperationStage::TemporaryKeyPublished),
                "journal rejects a stale expected stage after another transition");
    ok &= Check(!restarted.UpdateStage(endpoint, first.operation_id,
                EndpointOperationStage::BaselineKeyRestored,
                EndpointOperationStage::TemporaryKeyPublished),
                "journal rejects regression from baseline-key-restored stage");
    ok &= Check(!restarted.Complete(endpoint),
                "endpoint-only completion cannot delete a typed journal");
    ok &= Check(!restarted.Complete(endpoint, first.operation_id,
                                    EndpointOperationKind::Detach, records.front().stage),
                "typed completion rejects a different operation kind and retains the record");
    ok &= Check(!restarted.Complete(endpoint, first.operation_id,
                                    records.front().kind, EndpointOperationStage::IntentPersisted),
                "typed completion rejects a different stage and retains the record");
    ok &= Check(restarted.Complete(endpoint, first.operation_id,
                                   records.front().kind, records.front().stage),
                "typed completion requires matching endpoint, operation id, kind and stage");
    RemoveDirectoryW(dir.c_str());
    return ok;
}


bool TestConcurrentJournalStageUpdatesSerializeExpectedStage(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\ConcurrentStageCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr))
        return Check(false, "create concurrent stage journal directory");
    const std::wstring endpoint =
        L"{0.0.1.0000000E}.{11111111-2222-3333-4444-555555555555}";
    FileEndpointOperationJournal first_journal(dir);
    FileEndpointOperationJournal second_journal(dir);
    EndpointOperationIntent intent;
    ok &= Check(first_journal.Begin(endpoint, EndpointOperationKind::Attach, &intent),
                "create one durable intent for concurrent stage writers");

    std::atomic<bool> start{false};
    std::atomic<int> successful_updates{0};
    std::thread first([&]() {
        while (!start.load()) std::this_thread::yield();
        if (first_journal.UpdateStage(endpoint, intent.operation_id,
                EndpointOperationStage::IntentPersisted,
                EndpointOperationStage::TemporaryKeyCreated))
            ++successful_updates;
    });
    std::thread second([&]() {
        while (!start.load()) std::this_thread::yield();
        if (second_journal.UpdateStage(endpoint, intent.operation_id,
                EndpointOperationStage::IntentPersisted,
                EndpointOperationStage::TemporaryKeyCreated))
            ++successful_updates;
    });
    start.store(true);
    first.join();
    second.join();

    std::vector<EndpointOperationIntent> pending;
    ok &= Check(successful_updates.load() == 1,
                "only one concurrent writer may advance from the same expected stage");
    ok &= Check(first_journal.LoadPendingRecords(&pending) && pending.size() == 1 &&
                pending.front().operation_id == intent.operation_id &&
                pending.front().stage == EndpointOperationStage::TemporaryKeyCreated,
                "concurrent stage writers leave one valid monotonic durable record");
    if (!pending.empty())
        ok &= Check(first_journal.Complete(endpoint, intent.operation_id,
                    pending.front().kind, pending.front().stage),
                    "complete concurrent-stage fixture using its persisted identity");
    RemoveDirectoryW(dir.c_str());
    return ok;
}

bool TestJournalTruncatedRecordFailsClosedAndIsRetained(const std::wstring& root_dir) {
    bool ok = true;
    const std::wstring dir = root_dir + L"\\TruncatedJournalCase";
    if (!CreateDirectoryW(dir.c_str(), nullptr)) return Check(false, "create truncated journal directory");
    const std::wstring endpoint =
        L"{0.0.1.0000000D}.{11111111-2222-3333-4444-555555555555}";
    FileEndpointOperationJournal journal(dir);
    ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Attach, nullptr),
                "create valid record before truncation fixture");
    const std::wstring path =
        dir + L"\\0000000D_{11111111-2222-3333-4444-555555555555}.mbtxn";
    HANDLE h = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
    ok &= Check(h != INVALID_HANDLE_VALUE, "open journal to create truncated fixture");
    if (h != INVALID_HANDLE_VALUE) {
        const char partial[] = "MBJNL002";
        DWORD written = 0;
        ok &= Check(WriteFile(h, partial, sizeof(partial), &written, nullptr) &&
                    written == sizeof(partial), "write truncated journal fixture");
        SetEndOfFile(h);
        FlushFileBuffers(h);
        CloseHandle(h);
    }
    std::vector<std::wstring> pending;
    ok &= Check(!journal.LoadPending(&pending),
                "truncated journal blocks recovery instead of being skipped");
    ok &= Check(!journal.Complete(endpoint),
                "completion refuses to delete an invalid or truncated journal");
    const DWORD attributes = GetFileAttributesW(path.c_str());
    ok &= Check(attributes != INVALID_FILE_ATTRIBUTES,
                "invalid pending journal is retained for diagnosis and safe recovery");
    RecoveryIntegrationRegistry registry;
    RecoveryIntegrationBaselineStore baselines;
    baselines.values.emplace(endpoint, MakeRecoveryIntegrationBaseline(false));
    EndpointRecoveryEngine recovery(registry, baselines, &journal);
    ok &= Check(!recovery.RecoverAllPending(),
                "production RecoveryEngine rejects the truncated durable inventory");
    ok &= Check(registry.mutation_calls == 0,
                "truncated inventory is rejected before any Registry mutation");
    DeleteFileW(path.c_str());
    RemoveDirectoryW(dir.c_str());
    return ok;
}

int wmain() {
    const std::wstring dir = TempDirectory();
    if (!Check(!dir.empty(), "temporary journal directory")) return 1;
    bool ok = TestJournalOperationIdentityAndAtomicStageUpdates(dir);
    ok &= TestProductionRecoveryExecutorKindStageIntegrationMatrix(dir);
    ok &= TestProductionRecoveryInventoryMultipleAndCorruptRecords(dir);
    ok &= TestConcurrentJournalStageUpdatesSerializeExpectedStage(dir);
    ok &= TestBaselineFinalizeOrderSurvivesRestartBeforeOrphanMarkerCleanup(dir);
    ok &= TestJournalTruncatedRecordFailsClosedAndIsRetained(dir);
    ok &= TestInterruptedAttachRecoveryPreservesVendorChain(dir);
    ok &= TestFailedRecoveryKeepsJournalForRetry(dir);
    ok &= TestDetachRollbackAndRetryAfterSecondRegistryWrite(dir);
    ok &= TestInterruptedDetachRecoveryAfterCompositeWrite(dir);
    ok &= TestSimulatedAclRecoveryRetriesAfterOwnerInterruption(dir);
    ok &= TestSimulatedAclRecoveryRetriesAfterDaclInterruption(dir);
    ok &= TestSimulatedAclRecoveryFailsClosedAndRetainsJournal(dir);
    ok &= TestSimulatedAclRecoveryAfterAclAppliedBeforeJournalCompletion(dir);
    const std::wstring endpoint =
        L"{0.0.1.00000001}.{11111111-2222-3333-4444-555555555555}";
    const std::wstring invalid = L"{0.0.1.00000001}.{NOT-A-GUID}";
    const std::wstring journal_path =
        dir + L"\\00000001_{11111111-2222-3333-4444-555555555555}.mbtxn";
    {
        FileEndpointOperationJournal journal(dir);
        std::vector<std::wstring> pending;
        ok &= Check(journal.LoadPending(&pending) && pending.empty(),
                    "empty journal directory is clean");
        ok &= Check(!journal.Begin(invalid),
                    "malformed endpoint identity is rejected");
        EndpointOperationIntent created_intent;
        ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Detach,
                                  &created_intent),
                    "typed intent is durably created");
        EndpointOperationIntent resumed_intent;
        ok &= Check(journal.Begin(endpoint, EndpointOperationKind::Detach,
                                  &resumed_intent),
                    "same typed endpoint intent is idempotently resumed");
        ok &= Check(created_intent.operation_id == resumed_intent.operation_id &&
                    created_intent.kind == resumed_intent.kind &&
                    created_intent.stage == resumed_intent.stage,
                    "idempotent Begin preserves exact typed operation identity");
        ok &= Check(journal.LoadPending(&pending) && pending.size() == 1 &&
                    pending.front() == endpoint,
                    "pending endpoint is enumerated");
    }
    // Recreate the journal object to model a new process opening the same
    // ProgramData state directory after a crash/restart.
    {
        FileEndpointOperationJournal restarted(dir);
        std::vector<std::wstring> pending;
        ok &= Check(restarted.LoadPending(&pending) && pending.size() == 1 &&
                    pending.front() == endpoint,
                    "pending intent survives journal object/process restart");
        std::vector<EndpointOperationIntent> pending_records;
        ok &= Check(restarted.LoadPendingRecords(&pending_records) &&
                    pending_records.size() == 1,
                    "typed transaction identity remains available after restart");
        ok &= Check(restarted.Complete(
                        endpoint, pending_records.front().operation_id,
                        pending_records.front().kind, pending_records.front().stage),
                    "completed transaction removes its journal using persisted typed identity");
        ok &= Check(restarted.LoadPending(&pending) && pending.empty(),
                    "completed transaction is no longer pending");
        ok &= Check(!restarted.Complete(endpoint, pending_records.front().operation_id),
                    "completion fails closed when no record remains to prove OperationId identity");
    }

    // A corrupt record must fail closed: startup must not silently skip it
    // and then permit new endpoint mutations.
    HANDLE h = CreateFileW(journal_path.c_str(), GENERIC_WRITE, 0, nullptr,
                           CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    ok &= Check(h != INVALID_HANDLE_VALUE, "create corrupt journal fixture");
    if (h != INVALID_HANDLE_VALUE) {
        const char corrupt[] = "not-a-valid-endpoint-journal";
        DWORD written = 0;
        ok &= Check(WriteFile(h, corrupt, sizeof(corrupt), &written, nullptr) &&
                    written == sizeof(corrupt), "write corrupt journal fixture");
        FlushFileBuffers(h);
        CloseHandle(h);
    }
    {
        FileEndpointOperationJournal restarted(dir);
        std::vector<std::wstring> pending;
        ok &= Check(!restarted.LoadPending(&pending),
                    "corrupt journal blocks startup recovery");
    }
    DeleteFileW(journal_path.c_str());
    RemoveDirectoryW(dir.c_str());
    if (!ok) return 1;
    std::cout << "PASS: durable journal, restart persistence, idempotent begin/complete, endpoint validation and corrupt-record fail-closed behavior.\n";
    return 0;
}
