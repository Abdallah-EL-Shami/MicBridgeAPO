#include "app/apo_verification_service.h"

#include <iostream>
#include <optional>
#include <string>
#include <vector>

using namespace micbridge;

namespace {
bool Check(bool value, const char* message) {
    if (!value) std::cerr << "FAIL: " << message << "\n";
    return value;
}

class FakeRegistry final : public device::IEndpointRegistry {
public:
    bool read_ok = true;
    std::optional<device::RegistryValue> composite;
    int writes = 0;
    bool FxKeyExists(const std::wstring&, bool* exists) override {
        if (!exists) return false;
        *exists = composite.has_value();
        return true;
    }
    bool CaptureKeySecurity(const std::wstring&, bool,
                            device::RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot) return false;
        snapshot->captured = true;
        snapshot->self_relative_descriptor = {0x01, 0x00, 0x04, 0x80};
        return true;
    }
    bool ReadValue(const std::wstring&, const std::wstring&,
                   std::optional<device::RegistryValue>* value) override {
        if (!read_ok || !value) return false;
        *value = composite;
        return true;
    }
    bool WriteValue(const std::wstring&, const std::wstring&,
                    const device::RegistryValue&) override { ++writes; return true; }
    bool DeleteValue(const std::wstring&, const std::wstring&) override {
        ++writes; return true;
    }
    bool RemoveFxKeyIfEmpty(const std::wstring&) override { ++writes; return true; }
    bool ValidateSecurityDescriptor(
        const device::RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&,
        const device::RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(
        const std::wstring&, bool,
        const device::RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
};

class FakeValidator final : public device::IEndpointValidator {
public:
    bool active = true;
    bool IsActiveCaptureEndpoint(const std::wstring&) override { return active; }
};

class FakeRegistration final : public app::IApoRegistration {
public:
    app::RegistrationOperationResult result = app::RegistrationOperationResult::Success;
    bool registered = true;
    std::wstring expected_path = L"C:\\MicBridgeAPO.dll";
    int reads = 0;
    int writes = 0;
    app::RegistrationOperationResult IsRegisteredFor(const std::wstring& path, bool* value) override {
        ++reads;
        if (!value) return app::RegistrationOperationResult::Failure;
        *value = registered && path == expected_path;
        return result;
    }
    app::RegistrationOperationResult Register(const std::wstring&) override {
        ++writes; return app::RegistrationOperationResult::Success;
    }
    app::RegistrationOperationResult UnregisterIfMatches(const std::wstring&) override {
        ++writes; return app::RegistrationOperationResult::Success;
    }
};

device::RegistryValue Binding() {
    device::RegistryValue value;
    value.kind = device::RegistryValueKind::MultiString;
    value.multi_string_value = {L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}"};
    return value;
}
}

int main() {
    FakeRegistry registry;
    FakeValidator validator;
    FakeRegistration registration;
    app::ApoVerificationService service(registry, validator, registration);
    bool ok = true;

    registry.composite = Binding();
    registration.registered = false;
    auto result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent,
                "endpoint binding without COM registration is inconsistent");

    registry.composite->multi_string_value.push_back(
        L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}");
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent &&
                result.detail == std::wstring(L"DuplicateEndpointBinding"),
                "duplicate endpoint CLSID entries are inconsistent");
    registry.composite = Binding();

    registration.registered = true;
    result = service.Verify(L"endpoint", L"C:\\Wrong.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent,
                "a COM registration for a different DLL path is inconsistent");

    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", false);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent &&
                result.detail == std::wstring(L"ExpectedDllMissing"),
                "missing expected DLL is inconsistent");

    registration.result = app::RegistrationOperationResult::Failure;
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent,
                "missing metadata or COM read errors are inconsistent");

    registration.result = app::RegistrationOperationResult::Success;
    registration.registered = true;
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Verified,
                "matching endpoint, COM metadata and DLL verify");

    registry.composite.reset();
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::NotApplied,
                "no endpoint binding is NotApplied even when COM is registered");

    registry.composite = Binding();
    registry.read_ok = false;
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent,
                "Registry read errors are never treated as NotApplied");

    registry.read_ok = true;
    registry.composite = Binding();
    registry.composite->kind = device::RegistryValueKind::String;
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent,
                "unexpected CompositeFX value type is inconsistent");

    validator.active = false;
    result = service.Verify(L"endpoint", L"C:\\MicBridgeAPO.dll", true);
    ok &= Check(result.status == app::ApoVerificationStatus::Inconsistent,
                "inactive endpoint is inconsistent");

    ok &= Check(registry.writes == 0, "verification performs no endpoint Registry writes");
    ok &= Check(registration.writes == 0, "verification performs no COM registration writes");
    if (!ok) return 1;
    std::cout << "PASS: read-only APO verification states, Registry/COM failures, missing DLL, and zero writes.\n";
    return 0;
}
