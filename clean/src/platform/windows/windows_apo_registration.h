#pragma once
#ifndef _WIN32
#error "Windows APO registration is available only on Windows."
#endif
#include <windows.h>
#include <string>
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
namespace micbridge::platform::windows { void ConfigureApoRegistrationTestFailures(int fail_write_number, bool fail_restore_once); }
#endif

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
