#include "platform/windows/windows_endpoint_registry.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <sddl.h>

#include <cstdio>
#include <memory>
#include <string>
#include <vector>

namespace {
using namespace micbridge::platform::windows;
using micbridge::device::EndpointBaseline;

int failures = 0;
void Check(bool condition, const char* message) {
    if (!condition) {
        std::printf("FAIL: %s\n", message);
        ++failures;
    }
}

std::vector<std::uint8_t> MakeDescriptor() {
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"O:SYG:SYD:(A;;KA;;;SY)", SDDL_REVISION_1,
            &descriptor, nullptr))
        return {};
    const DWORD length = GetSecurityDescriptorLength(descriptor);
    std::vector<std::uint8_t> bytes(
        reinterpret_cast<std::uint8_t*>(descriptor),
        reinterpret_cast<std::uint8_t*>(descriptor) + length);
    LocalFree(descriptor);
    return bytes;
}

struct FakeState {
    std::vector<int> fx_factory_results;
    size_t fx_factory_index = 0;
    int parent_factory_calls = 0;
    int parent_restore_calls = 0;
    int fx_restore_calls = 0;
    std::vector<std::uint8_t> expected_fx_descriptor;
    std::vector<std::uint8_t> received_fx_descriptor;
    bool fx_exists = true;
} state;

class FakeOverride final : public IRegistrySecurityOverride {
public:
    FakeOverride(bool is_active, bool has_handle, bool is_parent)
        : active_(is_active), has_handle_(has_handle), parent_(is_parent) {}

    bool active() const noexcept override { return active_; }
    bool has_target_handle() const noexcept override { return has_handle_; }
    DWORD error() const noexcept override {
        return has_handle_ ? ERROR_SUCCESS : ERROR_ACCESS_DENIED;
    }
    DWORD failure_stage() const noexcept override { return 1; }
    bool adjust_returned_true() const noexcept override { return true; }
    DWORD adjust_last_error() const noexcept override { return ERROR_SUCCESS; }

    bool RestoreTo(const std::vector<std::uint8_t>& descriptor) noexcept override {
        ++state.fx_restore_calls;
        state.received_fx_descriptor = descriptor;
        return has_handle_ && descriptor == state.expected_fx_descriptor;
    }

    bool RestoreToWithInheritance(
        const std::vector<std::uint8_t>&) noexcept override {
        ++state.parent_restore_calls;
        return has_handle_ && parent_;
    }

private:
    bool active_;
    bool has_handle_;
    bool parent_;
};

std::unique_ptr<IRegistrySecurityOverride> CreateFakeOverride(
    HKEY, const std::wstring& path, bool) {
    if (path.size() >= 12 &&
        path.compare(path.size() - 12, 12, L"FxProperties") == 0) {
        if (state.fx_factory_index >= state.fx_factory_results.size())
            return std::make_unique<FakeOverride>(false, false, false);
        const int result = state.fx_factory_results[state.fx_factory_index++];
        if (result == 0)
            return std::make_unique<FakeOverride>(false, false, false);
        return std::make_unique<FakeOverride>(true, true, false);
    }
    ++state.parent_factory_calls;
    return std::make_unique<FakeOverride>(true, true, true);
}

bool FakeFxKeyExists(const std::wstring&, bool* exists) noexcept {
    if (!exists) return false;
    *exists = state.fx_exists;
    return true;
}

void TestFxOverrideInitializationAndReopenFailuresRemainRecoverable() {
    state = {};
    state.expected_fx_descriptor = MakeDescriptor();
    Check(!state.expected_fx_descriptor.empty(),
          "create valid immutable FxProperties security descriptor");
    state.fx_factory_results = {0, 0, 1};

    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor =
        state.expected_fx_descriptor;
    baseline.fx_key_security.captured = true;
    baseline.fx_key_security.self_relative_descriptor =
        state.expected_fx_descriptor;

    const std::wstring endpoint =
        L"{0.0.1.00000001}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";

    WindowsEndpointRegistry::SetOverrideFactoryForTesting(&CreateFakeOverride);
    WindowsEndpointRegistry::SetFxKeyExistsForTesting(&FakeFxKeyExists);
    {
        WindowsEndpointRegistry registry;
        Check(!registry.PrepareAttachSecurity(endpoint, baseline),
              "initial Fx override initialization failure must fail Attach preparation");
        Check(registry.AttachSecurityRestorePending(),
              "failed Fx initialization must retain mandatory restore state");
        Check(state.parent_factory_calls == 1,
              "parent override should remain retained after child initialization failure");

        Check(!registry.RestoreAttachSecurity(endpoint, baseline),
              "first Fx reopen failure must keep restoration incomplete");
        Check(registry.AttachSecurityRestorePending(),
              "failed Fx reopen must keep restoration pending");
        Check(state.parent_restore_calls == 1,
              "parent baseline should be restored before child reopen");

        Check(registry.RestoreAttachSecurity(endpoint, baseline),
              "retry should restore FxProperties from immutable baseline");
        Check(!registry.AttachSecurityRestorePending(),
              "successful retry should clear pending adapter state");
        Check(state.fx_restore_calls == 1,
              "successful retry should apply the Fx baseline exactly once");
        Check(state.received_fx_descriptor == state.expected_fx_descriptor,
              "retry must pass the original immutable Fx descriptor");
    }
    WindowsEndpointRegistry::SetOverrideFactoryForTesting(nullptr);
    WindowsEndpointRegistry::SetFxKeyExistsForTesting(nullptr);
}
}

int main() {
    TestFxOverrideInitializationAndReopenFailuresRemainRecoverable();
    std::printf("windows_endpoint_registry_tests: %s (%d failures)\n",
        failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
