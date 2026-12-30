#include "app/apo_command_service.h"

#include <cstdio>
#include <functional>
#include <string>
#include <vector>

using namespace micbridge;
using namespace micbridge::app;

namespace {
int failures = 0;
#define CHECK(x) do { if (!(x)) { ++failures; std::printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)

class FakeRegistration final : public IApoRegistration {
public:
    std::vector<std::string>* calls = nullptr;
    bool already_registered = false;
    RegistrationOperationResult query_result = RegistrationOperationResult::Success;
    RegistrationOperationResult register_result = RegistrationOperationResult::Success;
    RegistrationOperationResult unregister_result = RegistrationOperationResult::Success;

    RegistrationOperationResult IsRegisteredFor(const std::wstring&, bool* value) override {
        if (calls) calls->push_back("query");
        if (!value) return RegistrationOperationResult::Failure;
        *value = already_registered;
        return query_result;
    }
    RegistrationOperationResult Register(const std::wstring&) override {
        if (calls) calls->push_back("register");
        return register_result;
    }
    RegistrationOperationResult UnregisterIfMatches(const std::wstring&) override {
        if (calls) calls->push_back("unregister");
        return unregister_result;
    }
};

class FakeInventory final : public IEndpointBindingInventory {
public:
    std::vector<std::wstring> first;
    std::vector<std::wstring> second;
    bool first_ok = true;
    bool second_ok = true;
    int queries = 0;
    bool FindMicBridgeEndpoints(std::vector<std::wstring>* out) override {
        if (!out) return false;
        ++queries;
        if (queries == 1) {
            if (!first_ok) return false;
            *out = first;
            return true;
        }
        if (!second_ok) return false;
        *out = second;
        return true;
    }
};

class FakeBinding final : public IEndpointBinding {
public:
    std::vector<std::string>* calls = nullptr;
    device::BindingResult attach_result = device::BindingResult::Success;
    device::BindingResult detach_result = device::BindingResult::Success;
    std::vector<device::BindingResult> detach_results;
    std::function<void(const std::wstring&)> on_successful_detach;

    device::BindingResult Attach(const std::wstring&) override {
        if (calls) calls->push_back("attach");
        return attach_result;
    }
    std::vector<std::wstring> detached_endpoints;
    device::BindingResult Detach(const std::wstring& endpoint_id) override {
        if (calls) calls->push_back("detach");
        const size_t call_index = detached_endpoints.size();
        detached_endpoints.push_back(endpoint_id);
        const device::BindingResult result = call_index < detach_results.size()
            ? detach_results[call_index] : detach_result;
        if (result == device::BindingResult::Success && on_successful_detach)
            on_successful_detach(endpoint_id);
        return result;
    }
};

class FakeRecoveryJournal final : public IStartupRecoveryJournal {
public:
    std::vector<std::wstring> pending;
    bool load_result = true;
    int load_calls = 0;
    bool LoadPending(std::vector<std::wstring>* out) override {
        ++load_calls;
        if (!out || !load_result) return false;
        *out = pending;
        return true;
    }
};

void TestStartupRecoveryProcessesEveryPendingEndpoint() {
    FakeRecoveryJournal journal;
    journal.pending = {L"mic-1", L"mic-2"};
    FakeBinding binding;
    binding.on_successful_detach = [&journal](const std::wstring& endpoint_id) {
        for (auto it = journal.pending.begin(); it != journal.pending.end();) {
            if (*it == endpoint_id) it = journal.pending.erase(it);
            else ++it;
        }
    };
    StartupRecoveryService service(journal, binding);
    CHECK(service.RecoverPendingOperations());
    CHECK(journal.load_calls == 1);
    CHECK(journal.pending.empty());
    CHECK(binding.detached_endpoints.size() == 2);
    CHECK(binding.detached_endpoints[0] == L"mic-1");
    CHECK(binding.detached_endpoints[1] == L"mic-2");
}

void TestStartupRecoverySucceedsWhenJournalIsEmpty() {
    FakeRecoveryJournal journal;
    FakeBinding binding;
    StartupRecoveryService service(journal, binding);
    CHECK(service.RecoverPendingOperations());
    CHECK(journal.load_calls == 1);
    CHECK(binding.detached_endpoints.empty());
}

void TestStartupRecoveryFailsClosedWhenJournalCannotLoad() {
    FakeRecoveryJournal journal;
    journal.pending = {L"mic-1"};
    journal.load_result = false;
    FakeBinding binding;
    StartupRecoveryService service(journal, binding);
    CHECK(!service.RecoverPendingOperations());
    CHECK(journal.load_calls == 1);
    CHECK(binding.detached_endpoints.empty());
}

void TestStartupRecoveryStopsAtFirstDetachFailure() {
    FakeRecoveryJournal journal;
    journal.pending = {L"mic-1", L"mic-2"};
    FakeBinding binding;
    binding.detach_results = {device::BindingResult::Success,
                              device::BindingResult::RegistryFailure};
    binding.on_successful_detach = [&journal](const std::wstring& endpoint_id) {
        for (auto it = journal.pending.begin(); it != journal.pending.end();) {
            if (*it == endpoint_id) it = journal.pending.erase(it);
            else ++it;
        }
    };
    StartupRecoveryService service(journal, binding);
    CHECK(!service.RecoverPendingOperations());
    CHECK(binding.detached_endpoints.size() == 2);
    CHECK(binding.detached_endpoints[0] == L"mic-1");
    CHECK(binding.detached_endpoints[1] == L"mic-2");
    CHECK(journal.pending.size() == 1);
    CHECK(journal.pending[0] == L"mic-2");
}

void TestAttachRegistersBeforeBinding() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::Success);
    CHECK(calls.size() == 3);
    CHECK(calls[0] == "query" && calls[1] == "register" && calls[2] == "attach");
}

void TestAttachKeepsExistingRegistrationWhenBindingFails() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    registration.already_registered = true;
    FakeBinding binding; binding.calls = &calls;
    binding.attach_result = device::BindingResult::RegistryFailure;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::BindingFailure);
    CHECK(calls.size() == 2);
    CHECK(calls[0] == "query" && calls[1] == "attach");
}

void TestAttachRollsBackOnlyRegistrationCreatedByThisCall() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    binding.attach_result = device::BindingResult::RegistryFailure;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::BindingFailure);
    CHECK(calls.size() == 4);
    CHECK(calls[0] == "query" && calls[1] == "register" &&
          calls[2] == "attach" && calls[3] == "unregister");
}

void TestAttachReportsRollbackFailureSeparately() {
    FakeRegistration registration;
    registration.unregister_result = RegistrationOperationResult::Failure;
    FakeBinding binding;
    binding.attach_result = device::BindingResult::RegistryFailure;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::RollbackFailure);
}

void TestRegistrationFailureStopsBeforeBinding() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    registration.register_result = RegistrationOperationResult::Conflict;
    FakeBinding binding; binding.calls = &calls;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::RegistrationFailure);
    CHECK(calls.size() == 2 && calls[0] == "query" && calls[1] == "register");
}

void TestPartialRegistrationFailureRetriesBaselineRestore() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    registration.register_result = RegistrationOperationResult::Failure;
    registration.unregister_result = RegistrationOperationResult::Success;
    FakeBinding binding; binding.calls = &calls;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::RegistrationFailure);
    CHECK(calls.size() == 3 && calls[0] == "query" &&
          calls[1] == "register" && calls[2] == "unregister");
}

void TestPartialRegistrationRecoveryFailureIsReported() {
    FakeRegistration registration;
    registration.register_result = RegistrationOperationResult::Failure;
    registration.unregister_result = RegistrationOperationResult::Failure;
    FakeBinding binding;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"endpoint", L"MicBridgeAPO.dll") == ApoCommandResult::RollbackFailure);
}

void TestDetachOnlyDetachesEndpointAndNeverUnregistersCom() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    ApoCommandService service(registration, binding);
    CHECK(service.Detach(L"endpoint") == ApoCommandResult::Success);
    CHECK(calls.size() == 1 && calls[0] == "detach");
}

void TestUninstallDetachesBeforeRestoringCom() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    FakeInventory inventory;
    inventory.first = {L"mic-1", L"mic-2"};
    inventory.second = {};
    ApoCommandService service(registration, binding);
    CHECK(service.Uninstall(L"MicBridgeAPO.dll", inventory) == ApoCommandResult::Success);
    CHECK(inventory.queries == 2);
    CHECK(calls.size() == 3);
    CHECK(calls[0] == "detach" && calls[1] == "detach" && calls[2] == "unregister");
}

void TestUninstallWithNoMicBridgeEndpointsRestoresRegistration() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    FakeInventory inventory;
    ApoCommandService service(registration, binding);
    CHECK(service.Uninstall(L"MicBridgeAPO.dll", inventory) == ApoCommandResult::Success);
    CHECK(inventory.queries == 2);
    CHECK(calls.size() == 1 && calls[0] == "unregister");
}

void TestUninstallStopsOnDetachFailureAndKeepsCom() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    binding.detach_result = device::BindingResult::RegistryFailure;
    FakeInventory inventory;
    inventory.first = {L"mic-1", L"mic-2"};
    ApoCommandService service(registration, binding);
    CHECK(service.Uninstall(L"MicBridgeAPO.dll", inventory) == ApoCommandResult::BindingFailure);
    CHECK(inventory.queries == 1);
    CHECK(calls.size() == 1 && calls[0] == "detach");
}

void TestUninstallFailsClosedWhenSecondInventoryScanFails() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    FakeInventory inventory;
    inventory.second_ok = false;
    ApoCommandService service(registration, binding);
    CHECK(service.Uninstall(L"MicBridgeAPO.dll", inventory) == ApoCommandResult::BindingFailure);
    CHECK(inventory.queries == 2);
    CHECK(calls.empty());
}

void TestUninstallRejectsRemainingMicBridgeReferences() {
    std::vector<std::string> calls;
    FakeRegistration registration; registration.calls = &calls;
    FakeBinding binding; binding.calls = &calls;
    FakeInventory inventory;
    inventory.first = {L"mic-1"};
    inventory.second = {L"mic-1"};
    ApoCommandService service(registration, binding);
    CHECK(service.Uninstall(L"MicBridgeAPO.dll", inventory) == ApoCommandResult::BindingFailure);
    CHECK(calls.size() == 1 && calls[0] == "detach");
}

void TestEmptyArgumentsAreRejected() {
    FakeRegistration registration;
    FakeBinding binding;
    ApoCommandService service(registration, binding);
    CHECK(service.Attach(L"", L"MicBridgeAPO.dll") == ApoCommandResult::InvalidArgument);
    CHECK(service.Attach(L"endpoint", L"") == ApoCommandResult::InvalidArgument);
    CHECK(service.Detach(L"") == ApoCommandResult::InvalidArgument);
}
}

int main() {
    TestStartupRecoveryProcessesEveryPendingEndpoint();
    TestStartupRecoverySucceedsWhenJournalIsEmpty();
    TestStartupRecoveryFailsClosedWhenJournalCannotLoad();
    TestStartupRecoveryStopsAtFirstDetachFailure();
    TestAttachRegistersBeforeBinding();
    TestAttachKeepsExistingRegistrationWhenBindingFails();
    TestAttachRollsBackOnlyRegistrationCreatedByThisCall();
    TestAttachReportsRollbackFailureSeparately();
    TestRegistrationFailureStopsBeforeBinding();
    TestDetachOnlyDetachesEndpointAndNeverUnregistersCom();
    TestEmptyArgumentsAreRejected();
    if (failures) return 1;
    std::puts("PASS: attach/detach/uninstall orchestration, ordering and fail-closed rollback.");
    return 0;
}
