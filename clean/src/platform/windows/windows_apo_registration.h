#pragma once
#ifndef _WIN32
#error "Windows APO registration is available only on Windows."
#endif
#include <windows.h>
#include <string>

namespace micbridge::platform::windows {

enum class ApoRegistrationResult {
    Success,
    InvalidArgument,
    Conflict,
    RegistryFailure
};

// root is borrowed. Production uses HKLM; tests may supply an isolated HKCU key.
class WindowsApoRegistration final {
public:
    explicit WindowsApoRegistration(HKEY root = HKEY_LOCAL_MACHINE) noexcept;
    ApoRegistrationResult Register(const std::wstring& dll_path);
    ApoRegistrationResult IsRegisteredFor(const std::wstring& dll_path,
                                          bool* registered) const;
    ApoRegistrationResult UnregisterIfMatches(const std::wstring& dll_path);
private:
    HKEY root_;
};

} // namespace micbridge::platform::windows
