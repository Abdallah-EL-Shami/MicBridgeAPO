#pragma once

#include <cstdint>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace micbridge::device {

inline constexpr wchar_t kMicBridgeClsid[] =
    L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
inline constexpr wchar_t kKsNodeTypeAny[] =
    L"{00000000-0000-0000-0000-000000000000}";
inline constexpr wchar_t kFxAssociationValue[] =
    L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0";
inline constexpr wchar_t kFxEndpointEffectValue[] =
    L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7";
inline constexpr wchar_t kCompositeFxValue[] =
    L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15";

enum class RegistryValueKind { String, MultiString, Raw };

struct RegistryValue {
    RegistryValueKind kind = RegistryValueKind::String;
    std::wstring string_value;
    std::vector<std::wstring> multi_string_value;
    // Native Registry type and exact bytes for values not represented by the
    // legacy string helpers (DWORD, QWORD, BINARY, EXPAND_SZ, etc.).
    std::uint32_t native_type = 0;
    std::vector<std::uint8_t> raw_data;
};

struct NamedRegistryValue {
    std::wstring name;
    RegistryValue value;
};

struct RegistryKeySecuritySnapshot {
    bool captured = false;
    // Opaque SECURITY_DESCRIPTOR bytes in self-relative form. The Windows
    // adapter validates the descriptor before applying it to a live key.
    std::vector<std::uint8_t> self_relative_descriptor;
};

// One node in the immutable FxProperties registry-tree baseline. The root
// node uses an empty relative_path; descendants use backslash-separated
// relative paths. Values retain their native Registry type and exact bytes.
struct RegistryKeyTreeSnapshot {
    std::wstring relative_path;
    bool exists = false;
    std::wstring class_name;
    RegistryKeySecuritySnapshot security;
    std::vector<NamedRegistryValue> values;
    bool values_captured = false;
};

// Captures the complete FxProperties subtree. The endpoint-parent security
// descriptor remains in EndpointBaseline::device_key_security because Attach
// changes that key's ACL as a separate, explicit operation.
struct EndpointRegistryTreeSnapshot {
    bool captured = false;
    std::vector<RegistryKeyTreeSnapshot> fx_properties_keys;
};

// Pure decision contract for restoring the ACL captured in an immutable baseline.
// It deliberately does not touch the Registry; Windows integration is a later step.
enum class AclRestoreTarget {
    EndpointKey,
    FxPropertiesKey,
    LegacyBaselineUnavailable,
    InvalidBaseline,
    OriginalFxKeyMissing
};


// Minimal immutable restore image under development. It is additive while
// MBEPB006 and the existing Recovery adapter remain active; production callers
// must not switch to it until the new codec and Recovery lease are tested.
struct EndpointBaselineRestoreImage {
    bool fx_key_existed = false;
    RegistryKeySecuritySnapshot device_key_security;
    RegistryKeySecuritySnapshot fx_key_security;
    // Registry key Class is part of the root key identity/metadata. It is not
    // a vendor subtree and must be retained if the original key is recreated.
    std::wstring fx_key_class;
    // Presence, native type and raw bytes are the authoritative restore data.
    // Decoded values are carried by RegistryValue only for conflict-aware
    // Association/CompositeFX logic.
    std::optional<RegistryValue> association;
    std::optional<RegistryValue> composite_fx;
    // Read-only fallback seed; never written back by Detach/Recovery.
    std::optional<RegistryValue> endpoint_effect_seed;
};

struct EndpointBaseline {
    bool fx_key_existed = false;
    RegistryKeySecuritySnapshot device_key_security;
    RegistryKeySecuritySnapshot fx_key_security;
    std::optional<RegistryValue> endpoint_effect;
    std::optional<RegistryValue> association;
    std::optional<RegistryValue> composite_fx;
    // Complete value snapshot of FxProperties, including values unrelated to
    // MicBridge. The first-capture baseline remains immutable.
    std::vector<NamedRegistryValue> fx_values;
    bool fx_values_captured = false;
    // Full pre-Attach FxProperties subtree image. Kept separately from the
    // legacy direct-value inventory while MBEPB006 is introduced fail-closed.
    EndpointRegistryTreeSnapshot registry_tree;
};

// Transitional projection while the existing Baseline codec still stores the
// full tree. Only the root Class is read from that tree; no descendant,
// unrelated root value, or vendor ACL is copied into the restore image.
inline bool BuildEndpointBaselineRestoreImage(
    const EndpointBaseline& baseline, EndpointBaselineRestoreImage* image) {
    if (!image || !baseline.fx_key_existed ||
        !baseline.device_key_security.captured ||
        baseline.device_key_security.self_relative_descriptor.empty() ||
        !baseline.fx_key_security.captured ||
        baseline.fx_key_security.self_relative_descriptor.empty() ||
        !baseline.registry_tree.captured)
        return false;

    const RegistryKeyTreeSnapshot* root = nullptr;
    for (const auto& node : baseline.registry_tree.fx_properties_keys) {
        if (node.relative_path.empty()) {
            if (root || !node.exists || node.class_name.empty()) return false;
            root = &node;
        }
    }
    if (!root) return false;

    EndpointBaselineRestoreImage candidate;
    candidate.fx_key_existed = true;
    candidate.device_key_security = baseline.device_key_security;
    candidate.fx_key_security = baseline.fx_key_security;
    candidate.fx_key_class = root->class_name;
    candidate.association = baseline.association;
    candidate.composite_fx = baseline.composite_fx;
    candidate.endpoint_effect_seed = baseline.endpoint_effect;
    *image = std::move(candidate);
    return true;
}

// Compatibility bridge: materialize only a root-only tree for legacy adapter
// primitives. No descendants or unrelated root values are introduced.
inline bool BuildMinimalEndpointBaseline(
    const EndpointBaselineRestoreImage& image, EndpointBaseline* baseline) {
    if (!baseline || !image.fx_key_existed || image.fx_key_class.empty() ||
        !image.device_key_security.captured ||
        image.device_key_security.self_relative_descriptor.empty() ||
        !image.fx_key_security.captured ||
        image.fx_key_security.self_relative_descriptor.empty())
        return false;
    EndpointBaseline candidate;
    candidate.fx_key_existed = true;
    candidate.device_key_security = image.device_key_security;
    candidate.fx_key_security = image.fx_key_security;
    candidate.endpoint_effect = image.endpoint_effect_seed;
    candidate.association = image.association;
    candidate.composite_fx = image.composite_fx;
    RegistryKeyTreeSnapshot root;
    root.exists = true;
    root.class_name = image.fx_key_class;
    root.security = image.fx_key_security;
    root.values_captured = true;
    if (image.association)
        root.values.push_back({kFxAssociationValue, *image.association});
    if (image.composite_fx)
        root.values.push_back({kCompositeFxValue, *image.composite_fx});
    candidate.registry_tree.captured = true;
    candidate.registry_tree.fx_properties_keys.push_back(std::move(root));
    candidate.fx_values = candidate.registry_tree.fx_properties_keys.front().values;
    candidate.fx_values_captured = true;
    *baseline = std::move(candidate);
    return true;
}

inline AclRestoreTarget DetermineAclRestoreTarget(
    const EndpointBaseline& baseline, bool live_fx_key_exists) noexcept {
    const auto& device = baseline.device_key_security;
    const auto& fx = baseline.fx_key_security;

    // MBEPB001 has no security snapshots. Never synthesize an ACL baseline.
    if (!device.captured && !fx.captured)
        return AclRestoreTarget::LegacyBaselineUnavailable;
    if (!device.captured || device.self_relative_descriptor.empty() ||
        !fx.captured)
        return AclRestoreTarget::InvalidBaseline;

    if (baseline.fx_key_existed) {
        if (fx.self_relative_descriptor.empty())
            return AclRestoreTarget::InvalidBaseline;
        // The original child key is the ACL target. Do not silently fall back
        // to the parent if that original key has since disappeared.
        return live_fx_key_exists ? AclRestoreTarget::FxPropertiesKey
                                  : AclRestoreTarget::OriginalFxKeyMissing;
    }

    // FxProperties did not exist when the baseline was captured. Its parent
    // endpoint key is therefore the only possible ACL target, even if the
    // child now exists (for example, because Attach created it).
    if (!fx.self_relative_descriptor.empty())
        return AclRestoreTarget::InvalidBaseline;
    return AclRestoreTarget::EndpointKey;
}

struct EndpointOperationIntent;

// Opaque RAII lease for a validated temporary Registry key and its ownership
// marker. Platform adapters own the underlying handles for the lease lifetime.
class IEndpointTemporaryKeyLease {
public:
    virtual ~IEndpointTemporaryKeyLease() = default;
    // Populates the already-validated temporary key from the immutable full
    // Registry tree snapshot and verifies the copied values, classes and ACLs.
    // Implementations must be idempotent for retry after a partial population.
    virtual bool PopulateAndValidate(const EndpointRegistryTreeSnapshot&) {
        return false;
    }
    // Minimal reconstruction contract for an originally-existing FxProperties
    // key that disappeared. It contains only the original root Class, required
    // root ACL, and the two MicBridge-managed values. It deliberately carries
    // no historical vendor descendants or unrelated root values. Adapters
    // must fail closed until they implement and verify this exact image.
    virtual bool PopulateAndValidate(const EndpointBaselineRestoreImage&) {
        return false;
    }
    // Publishes only a fully populated and validated temporary key.
    virtual bool PublishToBaselineKey() { return false; }
};

class IEndpointRegistry {
public:
    virtual ~IEndpointRegistry() = default;
    virtual bool FxKeyExists(const std::wstring& device_id, bool* exists) = 0;
    // Captures owner, group and DACL for the endpoint parent or FxProperties.
    // A missing FxProperties key is a successful empty snapshot.
    virtual bool CaptureKeySecurity(const std::wstring& device_id, bool fx_key,
                                    RegistryKeySecuritySnapshot* snapshot) = 0;
    // Captures FxProperties and every descendant from retained parent handles.
    virtual bool CaptureFxRegistryTree(const std::wstring&, EndpointRegistryTreeSnapshot*) { return false; }
    // Creates only the owned temporary root key and its independent marker.
    // Population, security application, validation and publication are separate
    // durable steps; adapters without this primitive fail closed.
    virtual bool CreateBaselineTemporaryKey(
        const std::wstring&, const EndpointBaseline&,
        const EndpointOperationIntent&) { return false; }
    virtual bool CreateBaselineTemporaryKey(
        const std::wstring&, const EndpointBaselineRestoreImage&,
        const EndpointOperationIntent&) { return false; }
    // Opens the exact temporary root and its ownership marker, validates the
    // original Class plus EndpointId/OperationId, and returns an opaque lease.
    // The lease keeps both validated handles alive; adapters without this
    // capability fail closed. No Registry mutation is performed.
    virtual bool OpenValidatedBaselineTemporaryKey(
        const std::wstring&, const EndpointBaseline&,
        const EndpointOperationIntent&,
        std::unique_ptr<IEndpointTemporaryKeyLease>*) { return false; }
    virtual bool OpenValidatedBaselineTemporaryKey(
        const std::wstring&, const EndpointBaselineRestoreImage&,
        const EndpointOperationIntent&,
        std::unique_ptr<IEndpointTemporaryKeyLease>*) { return false; }
    // Remove the independent marker only after the exact typed Journal record
    // has been completed. Implementations must verify the published baseline.
    virtual bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring&, const EndpointBaseline&,
        const EndpointOperationIntent&) { return false; }
    virtual bool RemovePublishedBaselineOwnershipMarker(
        const std::wstring&, const EndpointBaselineRestoreImage&,
        const EndpointOperationIntent&) { return false; }
    // Retry a marker cleanup interrupted after durable Journal completion.
    // The caller invokes this only after a complete inventory finds no pending
    // operation for the endpoint.
    virtual bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring&, const EndpointBaseline&, bool* removed) {
        if (removed) *removed = false;
        return true;
    }
    virtual bool CleanupOrphanedBaselineOwnershipMarker(
        const std::wstring&, const EndpointBaselineRestoreImage&, bool* removed) {
        if (removed) *removed = false;
        return true;
    }
    virtual bool ReadValue(const std::wstring& device_id,
                           const std::wstring& value_name,
                           std::optional<RegistryValue>* value) = 0;
    virtual bool WriteValue(const std::wstring& device_id,
                            const std::wstring& value_name,
                            const RegistryValue& value) = 0;
    virtual bool DeleteValue(const std::wstring& device_id,
                             const std::wstring& value_name) = 0;
    // Returns true only when the key is verified absent (already absent or deleted).\n    // A present key with any value/subkey is preserved and reported as failure/incomplete.
    virtual bool RemoveFxKeyIfEmpty(const std::wstring& device_id) = 0;
    // Attach transaction keeps temporary parent/child overrides alive across writes.
    // Adapters without this contract fail closed.
    virtual bool PrepareAttachSecurity(const std::wstring&, const EndpointBaseline&) { return false; }
    virtual bool PrepareAttachSecurity(const std::wstring& endpoint_id,
                                       const EndpointBaseline& baseline,
                                       const EndpointOperationIntent& intent) {
        (void)intent;
        return PrepareAttachSecurity(endpoint_id, baseline);
    }
    virtual bool AttachSecurityRestorePending() const noexcept { return false; }
    virtual bool RestoreAttachSecurity(const std::wstring&, const EndpointBaseline&) { return false; }
    // Validate the immutable baseline before Detach makes any Registry changes.
    virtual bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) = 0;
    // Read-only recursive preflight before Detach/Recovery changes any Registry
    // values; parent DACL restoration propagates to the complete descendant tree.
    virtual bool PreflightParentSecurityRestore(
        const std::wstring& device_id,
        const RegistryKeySecuritySnapshot& snapshot) = 0;
    // Restore the original ACL target after value rollback and optional child-key cleanup.
    virtual bool RestoreKeySecurity(
        const std::wstring& device_id, bool fx_key,
        const RegistryKeySecuritySnapshot& snapshot) = 0;
};

class IEndpointBaselineStore {
public:
    virtual ~IEndpointBaselineStore() = default;
    virtual bool Load(const std::wstring& device_id,
                      std::optional<EndpointBaseline>* baseline) = 0;
    // Save must fail rather than replace an existing baseline.
    virtual bool SaveIfAbsent(const std::wstring& device_id,
                              const EndpointBaseline& baseline) = 0;
};

enum class BindingResult {
    Success,
    InvalidArgument,
    RegistryFailure,
    BaselineFailure,
    UnexpectedRegistryType
};

enum class EndpointOperationKind : std::uint32_t {
    Unspecified = 0,
    Attach = 1,
    Detach = 2
};

enum class EndpointOperationStage : std::uint32_t {
    IntentPersisted = 1,
    TemporaryKeyCreated = 2,
    TemporaryKeyValidated = 3,
    TemporaryKeyPublished = 4,
    // Original baseline key is fully restored and verified. The temporary
    // ownership marker remains until durable Journal finalization.
    BaselineKeyRestored = 5
};

struct EndpointOperationIntent {
    std::wstring endpoint_id;
    std::wstring operation_id;
    std::wstring temporary_key_name;
    EndpointOperationKind kind = EndpointOperationKind::Unspecified;
    EndpointOperationStage stage = EndpointOperationStage::IntentPersisted;
};

class IEndpointOperationJournal {
public:
    virtual ~IEndpointOperationJournal() = default;
    // Persist intent before the first registry mutation. A pending record is
    // recovered conservatively by restoring the endpoint baseline.
    virtual bool Begin(const std::wstring& endpoint_id) = 0;
    // Typed intent is durable before any Registry key creation. Existing
    // test adapters may keep implementing the legacy overload until migrated.
    virtual bool Begin(const std::wstring& endpoint_id,
                       EndpointOperationKind kind,
                       EndpointOperationIntent* intent) {
        (void)kind;
        if (intent) *intent = {};
        return Begin(endpoint_id);
    }
    // Explicit recovery may consume an interrupted Attach intent while
    // performing Detach restoration. It must preserve the original record;
    // ordinary Begin remains strict and rejects operation-kind changes.
    virtual bool BeginRecovery(const std::wstring& endpoint_id,
                               EndpointOperationKind recovery_kind,
                               EndpointOperationIntent* intent) {
        return Begin(endpoint_id, recovery_kind, intent);
    }
    // Enumerate durable pending operations. Recovery must fail closed if the
    // journal cannot provide a complete, validated inventory.
    virtual bool LoadPendingRecords(
        std::vector<EndpointOperationIntent>* intents) const {
        if (intents) intents->clear();
        return false;
    }
    // Persist a monotonic stage transition for the exact pending operation.
    // Implementations must reject a different OperationId and preserve the
    // last valid record if the durable update fails.
    virtual bool UpdateStage(const std::wstring& endpoint_id,
                             const std::wstring& operation_id,
                             EndpointOperationStage expected_stage,
                             EndpointOperationStage next_stage) {
        (void)endpoint_id;
        (void)operation_id;
        (void)expected_stage;
        (void)next_stage;
        return false;
    }
    // Endpoint-only completion is retained for source compatibility but must
    // not complete a typed durable operation. Production callers supply both
    // endpoint and the original OperationId.
    virtual bool Complete(const std::wstring& endpoint_id) = 0;
    virtual bool Complete(const std::wstring& endpoint_id,
                          const std::wstring& operation_id) {
        (void)endpoint_id;
        (void)operation_id;
        return false;
    }
    // Complete only the exact durable operation state observed by the caller.
    virtual bool Complete(const std::wstring& endpoint_id,
                          const std::wstring& operation_id,
                          EndpointOperationKind kind,
                          EndpointOperationStage stage) {
        (void)endpoint_id;
        (void)operation_id;
        (void)kind;
        (void)stage;
        return false;
    }
};

class IEndpointValidator {
public:
    virtual ~IEndpointValidator() = default;
    // Must re-query the live endpoint state immediately before any registry write.
    virtual bool IsActiveCaptureEndpoint(const std::wstring& endpoint_id) = 0;
};

enum class RecoveryResult {
    NoPending,
    Recovered,
    Failed
};

// Independent recovery coordinator. It validates the durable pending journal
// inventory and delegates baseline restoration without calling Attach/Detach.
class EndpointRecoveryEngine final {
public:
    EndpointRecoveryEngine(IEndpointRegistry& registry,
                           IEndpointBaselineStore& baselines,
                           IEndpointOperationJournal* journal) noexcept;
    RecoveryResult RecoverPendingOperation(
        const std::wstring& endpoint_id,
        BindingResult* failure_reason = nullptr);
    // Load and validate the complete pending inventory once, then recover
    // each original intent directly without routing through Detach().
    bool RecoverAllPending(
        BindingResult* failure_reason = nullptr,
        std::vector<std::wstring>* recovered_endpoint_ids = nullptr);
    // Retry only the post-Complete orphan marker cleanup for this endpoint;
    // this path never reads or creates a Journal record.
    bool CleanupOrphanedBaselineMarker(
        const std::wstring& endpoint_id, bool* marker_removed = nullptr);
private:
    IEndpointRegistry& registry_;
    IEndpointBaselineStore& baselines_;
    IEndpointOperationJournal* journal_;
};

class EndpointBindingManager final {
public:
    EndpointBindingManager(IEndpointRegistry& registry,
                           IEndpointBaselineStore& baselines,
                           IEndpointValidator& validator,
                           IEndpointOperationJournal* journal = nullptr,
                           bool require_journal = false) noexcept;

    bool RecoverPendingOperations(BindingResult* failure_reason = nullptr);
    BindingResult Attach(const std::wstring& device_id);
    BindingResult Detach(const std::wstring& device_id);

private:
    IEndpointRegistry& registry_;
    IEndpointBaselineStore& baselines_;
    IEndpointValidator& validator_;
    IEndpointOperationJournal* journal_;
    bool require_journal_;
    // Set only after a complete validated recovery gate or a fully completed
    // endpoint operation; cleared as soon as a new durable intent is begun.
    bool recovery_gate_satisfied_ = false;
    // Endpoints recovered during the startup-wide pass reached the original
    // baseline. Detach is already satisfied; Attach may start a new operation.
    std::set<std::wstring> startup_recovered_endpoints_;
};

} // namespace micbridge::device
