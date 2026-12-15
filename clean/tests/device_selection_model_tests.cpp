#include "ui/device_selection_model.h"

#include <cstdio>
#include <vector>

using namespace micbridge::ui;

namespace {
int failures = 0;
#define CHECK(x) do { if (!(x)) { ++failures; std::printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)

std::vector<DeviceSnapshot> Inventory() {
    return {{L"mic-A", L"Microphone A", 1}, {L"mic-B", L"Microphone B", 1}};
}

void TestSelectionRequestsLiveVerificationWithoutApplying() {
    DeviceSelectionModel model;
    model.Refresh(Inventory());
    auto request = model.Select(L"mic-A");
    CHECK(request.has_value());
    CHECK(model.Selected().verification == VerificationState::Pending);
    CHECK(!model.CanAttach());
    CHECK(!model.IsApplied(L"mic-A"));
}

void TestStaleVerificationIsIgnoredAfterSelectionChanges() {
    DeviceSelectionModel model;
    model.Refresh(Inventory());
    auto first = model.Select(L"mic-A");
    auto second = model.Select(L"mic-B");
    CHECK(first && second);
    CHECK(!model.CompleteVerification({first->request_id, L"mic-A",
        VerificationState::Verified, 0, L"stale"}));
    CHECK(model.SelectedEndpointId() && *model.SelectedEndpointId() == L"mic-B");
    CHECK(model.Selected().verification == VerificationState::Pending);
    CHECK(model.CompleteVerification({second->request_id, L"mic-B",
        VerificationState::Verified, 0, L"active and unique"}));
    CHECK(model.CanAttach());
}

void TestHotPlugMissingAndReturnRequiresFreshVerification() {
    DeviceSelectionModel model;
    model.Refresh(Inventory());
    auto request = model.Select(L"mic-A");
    CHECK(request.has_value());
    CHECK(model.CompleteVerification({request->request_id, L"mic-A",
        VerificationState::Verified, 0, L"verified"}));
    model.Refresh({{L"mic-B", L"Microphone B", 1}});
    CHECK(model.Selected().verification == VerificationState::Missing);
    CHECK(!model.CanAttach());
    model.Refresh(Inventory());
    CHECK(model.Selected().verification == VerificationState::Pending);
    CHECK(!model.CanAttach());
}

void TestAppliedBindingSurvivesSelectionSwitchAndClear() {
    DeviceSelectionModel model;
    model.Refresh(Inventory());
    model.SetApplied(L"mic-A", true);
    model.Select(L"mic-B");
    CHECK(model.IsApplied(L"mic-A"));
    CHECK(!model.CanDetachSelected());
    model.ClearSelection();
    CHECK(model.IsApplied(L"mic-A"));
    CHECK(model.AppliedEndpoints().size() == 1);
}

void TestTimeoutAndInactiveEndpoint() {
    DeviceSelectionModel model;
    model.Refresh(Inventory());
    auto request = model.Select(L"mic-A");
    CHECK(request.has_value());
    CHECK(model.MarkVerificationTimedOut(request->request_id, L"mic-A"));
    CHECK(model.Selected().verification == VerificationState::TimedOut);
    model.Refresh({{L"mic-A", L"Microphone A", 2}});
    CHECK(model.Selected().verification == VerificationState::Inactive);
    CHECK(!model.CanAttach());
}
}

int main() {
    TestSelectionRequestsLiveVerificationWithoutApplying();
    TestStaleVerificationIsIgnoredAfterSelectionChanges();
    TestHotPlugMissingAndReturnRequiresFreshVerification();
    TestAppliedBindingSurvivesSelectionSwitchAndClear();
    TestTimeoutAndInactiveEndpoint();
    std::printf("device_selection_model_tests: %s (%d failures)\n",
                failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
