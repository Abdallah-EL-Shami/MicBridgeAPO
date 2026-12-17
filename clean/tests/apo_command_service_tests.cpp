#include "app/apo_command_service.h"

#include <cstdio>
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

class FakeBinding final : public IEndpointBinding {
public:
    std::vector<std::string>* calls = nullptr;
    device::BindingResult attach_result = device::BindingResult::Success;
    device::BindingResult detach_result = device::BindingResult::Success;

    device::BindingResult Attach(const std::wstring&) override {
        if (calls) calls->push_back("attach");
        return attach_result;
    }
    device::BindingResult Detach(const std::wstring&) override {
        if (calls) calls->push_back("detach");
        return detach_result;
    }
};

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
    TestAttachRegistersBeforeBinding();
    TestAttachKeepsExistingRegistrationWhenBindingFails();
    TestAttachRollsBackOnlyRegistrationCreatedByThisCall();
    TestAttachReportsRollbackFailureSeparately();
    TestRegistrationFailureStopsBeforeBinding();
    TestDetachOnlyDetachesEndpointAndNeverUnregistersCom();
    TestEmptyArgumentsAreRejected();
    if (failures) return 1;
    std::puts("PASS: attach/detach command orchestration, ordering and rollback.");
    return 0;
}
