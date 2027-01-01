#pragma once
#ifndef _WIN32
#error "Registry ownership transactions are available only on Windows."
#endif

#include <windows.h>
#include <string>

namespace micbridge::platform::windows {

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
using BeforeCommittedTargetOpenHookForTesting =
    void (*)(HKEY hive, const std::wstring& target_key_path);
void SetBeforeCommittedTargetOpenHookForTesting(
    BeforeCommittedTargetOpenHookForTesting hook) noexcept;
using BeforeOwnedTemporaryRenameHookForTesting =
    void (*)(HKEY hive, const std::wstring& temporary_key_path,
             const std::wstring& published_key_path);
void SetBeforeOwnedTemporaryRenameHookForTesting(
    BeforeOwnedTemporaryRenameHookForTesting hook) noexcept;
using BeforeBaselineMarkerRemovalHookForTesting =
    void (*)(HKEY hive, const std::wstring& target_key_path,
             const std::wstring& marker_key_path);
void SetBeforeBaselineMarkerRemovalHookForTesting(
    BeforeBaselineMarkerRemovalHookForTesting hook) noexcept;
#endif

// Creates target_key_path and a MicBridge ownership record in marker_key_path
// as one KTM/Transactional Registry operation. Both paths must be in the same
// registry hive. Existing target or marker keys are never claimed or replaced.
// Returns ERROR_SUCCESS only after CommitTransaction succeeds.
LONG CreateRegistryKeyWithOwnershipMarker(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    std::wstring* operation_id,
    HKEY* created_target_handle = nullptr);

// Creates a target using an OperationId already durably assigned by the
// endpoint journal. The same GUID is written to the target Key Class and the
// independent ownership marker; this function never generates a replacement ID.
LONG CreateRegistryKeyWithOwnershipMarkerForOperation(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    const std::wstring& operation_id,
    HKEY* created_target_handle = nullptr);

// Creates a temporary key with a caller-supplied original Class while
// retaining the durable OperationId in its independent ownership marker.
LONG CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
    HKEY hive, const std::wstring& target_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& original_class,
    HKEY* created_target_handle = nullptr);

// Publishes the exact owned temporary key handle under the final name. The
// temporary key must be MBAPO-Txn-{OperationId}; its Class and independent
// marker must both match endpoint_id and operation_id. Rename is handle-based,
// so replacing the temporary path after validation cannot redirect publication.
// A pre-existing destination is never overwritten.
// Returns the retained published handle when requested.
// Opens the exact temporary key and its independent marker, validates both identities,
// and returns the retained handles for subsequent handle-relative population.
// On failure both outputs remain null. The caller owns and must close both handles.
LONG OpenValidatedOwnedTemporaryKeyForOperation(
    HKEY hive, const std::wstring& temporary_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& expected_class,
    HKEY* temporary_handle, HKEY* marker_handle);

// Handle-based publication of a validated temporary key. The exact retained
// temporary and marker handles are checked against the endpoint, OperationId,
// and original Class before an atomic rename to the final name.
LONG PublishValidatedTemporaryKeyHandleForOperation(
    HKEY temporary_handle, HKEY marker_handle, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& expected_class,
    const std::wstring& published_name);

LONG PublishOwnedTemporaryKeyForOperation(
    HKEY hive,
    const std::wstring& temporary_key_path,
    const std::wstring& published_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    const std::wstring& operation_id,
    HKEY* published_target_handle = nullptr);

// Publishes a temporary key after validating its expected original Class;
// the independent marker must still match endpoint_id and OperationId.
LONG PublishTemporaryKeyWithClassForOperation(
    HKEY hive, const std::wstring& temporary_key_path,
    const std::wstring& published_key_path, const std::wstring& marker_key_path,
    const std::wstring& endpoint_id, const std::wstring& operation_id,
    const std::wstring& expected_class,
    HKEY* published_target_handle = nullptr);

// Removes only the temporary ownership marker after the published target has
// been verified to retain its original baseline Class. Both keys are opened
// transactionally; deletion is performed through the validated marker handle.
// The caller must durably record BaselineKeyRestored and complete the Journal
// before invoking this target-validating cleanup API.
LONG RemovePublishedBaselineOwnershipMarkerForOperation(
    HKEY hive, const std::wstring& published_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& expected_class);

// Deletes target_key_path and its marker in one transaction only when the
// marker is structurally valid, identifies endpoint_id, and the target key is
// completely empty. A missing target is already clean; its marker is preserved.
// Removes an orphaned temporary ownership marker after the endpoint Journal has
// completed. It validates the marker's endpoint and OperationId and deletes only
// the validated marker handle; it never opens or modifies FxProperties.
LONG ReadOwnershipMarkerOperationId(
    HKEY hive, const std::wstring& marker_key_path,
    const std::wstring& endpoint_id, std::wstring* operation_id);

LONG RemoveOrphanOwnershipMarkerForOperation(
    HKEY hive, const std::wstring& marker_key_path,
    const std::wstring& endpoint_id, const std::wstring& operation_id);

LONG RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    bool* target_absent);

} // namespace micbridge::platform::windows
