#include "platform/windows/windows_endpoint_registry.h"
#include "device/endpoint_binding_manager.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <sddl.h>

#include <cstdio>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace {
using namespace micbridge::platform::windows;
using namespace micbridge::device;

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
    *exists = true;
    return true;
}

class FakeBaselineStore final : public IEndpointBaselineStore {
public:
    explicit FakeBaselineStore(EndpointBaseline baseline)
        : baseline_(std::move(baseline)) {}
    bool Load(const std::wstring&, std::optional<EndpointBaseline>* baseline) override {
        if (!baseline) return false;
        *baseline = baseline_;
        return true;
    }
    bool SaveIfAbsent(const std::wstring&, const EndpointBaseline&) override {
        return true;
    }
private:
    EndpointBaseline baseline_;
};

class FakeValidator final : public IEndpointValidator {
public:
    bool IsActiveCaptureEndpoint(const std::wstring&) override { return true; }
};

class FakeJournal final : public IEndpointOperationJournal {
public:
    bool pending = false;
    int begin_calls = 0;
    int complete_calls = 0;
    bool Begin(const std::wstring&) override {
        ++begin_calls;
        pending = true;
        return true;
    }
    bool Complete(const std::wstring&) override {
        ++complete_calls;
        pending = false;
        return true;
    }
};

// The real Windows adapter is used only for its Attach security lifecycle.
// All ordinary Registry reads/writes in the manager are isolated in memory.
class AdapterBackedRegistry final : public IEndpointRegistry {
public:
    AdapterBackedRegistry(
        WindowsEndpointRegistry& adapter, EndpointBaseline baseline)
        : adapter_(adapter), baseline_(std::move(baseline)) {}

    bool FxKeyExists(const std::wstring&, bool* exists) override {
        if (!exists) return false;
        *exists = true;
        return true;
    }
    bool CaptureKeySecurity(const std::wstring&, bool,
                            RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot) return false;
        snapshot->captured = true;
        snapshot->self_relative_descriptor = {1};
        return true;
    }
    bool CaptureFxValues(const std::wstring&,
                         std::vector<NamedRegistryValue>* snapshot) override {
        if (!snapshot) return false;
        snapshot->clear();
        for (const auto& entry : values)
            snapshot->push_back({entry.first, entry.second});
        return true;
    }
    bool ReadValue(const std::wstring&, const std::wstring& name,
                   std::optional<RegistryValue>* value) override {
        if (!value) return false;
        const auto it = values.find(name);
        if (it == values.end()) value->reset();
        else *value = it->second;
        return true;
    }
    bool WriteValue(const std::wstring&, const std::wstring& name,
                    const RegistryValue& value) override {
        values[name] = value;
        return true;
    }
    bool DeleteValue(const std::wstring&, const std::wstring& name) override {
        values.erase(name);
        return true;
    }
    bool RemoveFxKeyIfEmpty(const std::wstring&) override {
        return values.empty();
    }
    bool PrepareAttachSecurity(const std::wstring& endpoint,
                               const EndpointBaseline& baseline) override {
        return adapter_.PrepareAttachSecurity(endpoint, baseline);
    }
    bool AttachSecurityRestorePending() const noexcept override {
        return adapter_.AttachSecurityRestorePending();
    }
    bool RestoreAttachSecurity(const std::wstring& endpoint,
                               const EndpointBaseline& baseline) override {
        return adapter_.RestoreAttachSecurity(endpoint, baseline);
    }
    bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&, const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(const std::wstring& endpoint, bool fx_key,
                            const RegistryKeySecuritySnapshot& snapshot) override {
        if (!snapshot.captured || snapshot.self_relative_descriptor.empty())
            return false;
        // Detach restores the parent first. Route that recovery stage through
        // the real adapter lifecycle so its retained Fx override is retried
        // by EndpointBindingManager, not manually by the test.
        if (!fx_key && adapter_.AttachSecurityRestorePending())
            return adapter_.RestoreAttachSecurity(endpoint, baseline_);
        return true;
    }

private:
    WindowsEndpointRegistry& adapter_;
    EndpointBaseline baseline_;
    std::map<std::wstring, RegistryValue> values;
};

void TestFxOverrideFailuresKeepJournalPendingUntilRecovery() {
    state = {};
    state.expected_fx_descriptor = MakeDescriptor();
    Check(!state.expected_fx_descriptor.empty(),
          "create valid immutable FxProperties security descriptor");
    // First factory call fails while creating the Fx override. The immediate
    // rollback reopen fails too. A later recovery retry receives a valid handle.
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
        WindowsEndpointRegistry adapter;
        AdapterBackedRegistry registry(adapter, baseline);
        FakeBaselineStore baselines(baseline);
        FakeValidator validator;
        FakeJournal journal;
        EndpointBindingManager manager(registry, baselines, validator, &journal);

        Check(manager.Attach(endpoint) == BindingResult::RegistryFailure,
              "Attach must fail when Fx override creation and rollback reopen fail");
        Check(state.fx_factory_index == 2,
              "Attach and its immediate rollback must both attempt Fx override creation");
        Check(registry.AttachSecurityRestorePending(),
              "failed rollback must retain mandatory adapter restoration state");
        Check(journal.pending && journal.begin_calls == 1 &&
                  journal.complete_calls == 0,
              "Journal must remain pending after native Fx restore failure");

        Check(manager.Detach(endpoint) == BindingResult::Success,
              "Detach recovery must retry Fx override restoration and verify the endpoint");
        Check(!registry.AttachSecurityRestorePending(),
              "successful manager recovery must clear adapter restore state");
        Check(state.fx_factory_index == 3 && state.fx_restore_calls == 1 &&
                  state.received_fx_descriptor == state.expected_fx_descriptor,
              "Detach recovery must apply the original Fx descriptor exactly once");
        Check(!journal.pending && journal.begin_calls == 2 &&
                  journal.complete_calls == 1,
              "Journal may complete only after manager recovery verification");
        Check(state.parent_factory_calls == 1 && state.parent_restore_calls == 1,
              "parent override must remain retained and be restored before FxProperties");
    }
    WindowsEndpointRegistry::SetOverrideFactoryForTesting(nullptr);
    WindowsEndpointRegistry::SetFxKeyExistsForTesting(nullptr);
}
}

int main() {
    TestFxOverrideFailuresKeepJournalPendingUntilRecovery();
    std::printf("windows_endpoint_registry_tests: %s (%d failures)\n",
        failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
