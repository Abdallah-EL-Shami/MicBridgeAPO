#pragma once

#ifndef _WIN32
#error "Registry security override is available only on Windows."
#endif

#include <windows.h>
#include <cstdint>
#include <string>
#include <vector>

namespace micbridge::platform::windows {

// Temporarily grants the local Administrators group only the registry rights
// needed to create FxProperties and write its values. The exact original
// Owner/Group/DACL descriptor is restored by Restore().
class RegistrySecurityOverride final {
public:
    RegistrySecurityOverride(HKEY root, const std::wstring& subkey) noexcept;
    ~RegistrySecurityOverride();

    RegistrySecurityOverride(const RegistrySecurityOverride&) = delete;
    RegistrySecurityOverride& operator=(const RegistrySecurityOverride&) = delete;

    bool active() const noexcept { return active_; }
    DWORD error() const noexcept { return error_; }
    bool Restore() noexcept;

private:
    bool EnableRequiredPrivileges() noexcept;
    bool RestorePrivileges() noexcept;
    bool CaptureOriginalDescriptor() noexcept;
    bool ApplyTemporaryOwnerAndDacl() noexcept;

    HKEY root_ = nullptr;
    std::wstring subkey_;
    std::vector<std::uint8_t> original_descriptor_;
    HANDLE token_ = nullptr;
    TOKEN_PRIVILEGES previous_take_ownership_{};
    TOKEN_PRIVILEGES previous_restore_{};
    bool take_ownership_changed_ = false;
    bool restore_changed_ = false;
    bool active_ = false;
    bool restored_ = false;
    DWORD error_ = ERROR_SUCCESS;
};

} // namespace micbridge::platform::windows
