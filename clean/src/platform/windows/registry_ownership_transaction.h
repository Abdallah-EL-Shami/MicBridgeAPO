#pragma once
#ifndef _WIN32
#error "Registry ownership transactions are available only on Windows."
#endif

#include <windows.h>
#include <string>

namespace micbridge::platform::windows {

// Creates target_key_path and a MicBridge ownership record in marker_key_path
// as one KTM/Transactional Registry operation. Both paths must be in the same
// registry hive. Existing target or marker keys are never claimed or replaced.
// Returns ERROR_SUCCESS only after CommitTransaction succeeds.
LONG CreateRegistryKeyWithOwnershipMarker(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    std::wstring* operation_id);

} // namespace micbridge::platform::windows
