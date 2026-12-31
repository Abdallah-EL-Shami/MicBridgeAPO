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

// Deletes target_key_path and its marker in one transaction only when the
// marker is structurally valid, identifies endpoint_id, and the target key is
// completely empty. A missing target is already clean; its marker is preserved.
LONG RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    bool* target_absent);

} // namespace micbridge::platform::windows
