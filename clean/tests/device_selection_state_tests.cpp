#include "device/device_selection_state.h"

#include <cstdio>
#include <vector>

using namespace micbridge::device;

namespace {
int failures = 0;
#define CHECK(x) do { if (!(x)) { ++failures; std::printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)

std::vector<DeviceSnapshot> Inventory() {
    return {{L"mic-A", L"Microphone A", 1}, {L"mic-B", L"Microphone B", 1}};
}

void TestNoDefaultSelectionAndSelectionStartsVerification() {
    DeviceSelectionState model;
    auto refresh = model.Refresh(Inventory());
    CHECK(!refresh);
    CHECK(!model.SelectedEndpointId());
    CHECK(!model.ShouldShowApplyButton());

    auto request = model.Select(L"mic-A");
    CHECK(request.has_value());
    CHECK(model.Selected().verification == VerificationState::Pending);
    CHECK(!model.ShouldShowApplyButton());
    CHECK(!model.CanAttach());
    CHECK(!model.IsApplied(L"mic-A"));
}

void TestStaleVerificationIgnoredAfterSelectionChanges() {
    DeviceSelectionState model;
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
    CHECK(model.ShouldShowApplyButton());
    CHECK(model.CanAttach());
}

void TestRefreshPreservesSelectionAndStartsFreshVerification() {
    DeviceSelectionState model;
    model.Refresh(Inventory());
    auto selected = model.Select(L"mic-A");
    CHECK(selected);
    CHECK(model.CompleteVerification({selected->request_id, L"mic-A",
        VerificationState::Verified, 0, L"verified"}));

    auto refreshed = model.Refresh(Inventory());
    CHECK(refreshed.has_value());
    CHECK(refreshed->endpoint_id == L"mic-A");
    CHECK(model.SelectedEndpointId() && *model.SelectedEndpointId() == L"mic-A");
    CHECK(model.Selected().verification == VerificationState::Pending);
    CHECK(!model.ShouldShowApplyButton());
    CHECK(!model.CanAttach());
}

void TestHotPlugMissingAndReturnRequiresFreshVerification() {
    DeviceSelectionState model;
    model.Refresh(Inventory());
    auto request = model.Select(L"mic-A");
    CHECK(request);
    CHECK(model.CompleteVerification({request->request_id, L"mic-A",
        VerificationState::Verified, 0, L"verified"}));

    auto missing = model.Refresh({{L"mic-B", L"Microphone B", 1}});
    CHECK(!missing);
    CHECK(model.Selected().verification == VerificationState::Missing);
    CHECK(!model.CanAttach());

    auto returned = model.Refresh(Inventory());
    CHECK(returned);
    CHECK(returned->endpoint_id == L"mic-A");
    CHECK(model.Selected().verification == VerificationState::Pending);
    CHECK(!model.CanAttach());
}

void TestAppliedBindingSurvivesSelectionSwitchAndClearCaseInsensitively() {
    DeviceSelectionState model;
    model.Refresh(Inventory());
    model.SetApplied(L"MIC-A", true);
    CHECK(model.IsApplied(L"mic-a"));
    model.Select(L"mic-B");
    CHECK(model.IsApplied(L"mic-A"));
    CHECK(!model.CanDetachSelected());
    model.ClearSelection();
    CHECK(model.IsApplied(L"mic-A"));
    CHECK(model.AppliedEndpoints().size() == 1);
}

void TestButtonVisibilityAndTimeoutSemantics() {
    DeviceSelectionState model;
    model.Refresh(Inventory());
    auto request = model.Select(L"mic-A");
    CHECK(request);
    CHECK(!model.ShouldShowApplyButton());
    CHECK(model.MarkVerificationTimedOut(request->request_id, L"mic-A"));
    CHECK(model.ShouldShowApplyButton());
    CHECK(!model.CanAttach());
    model.Refresh({{L"mic-A", L"Microphone A", 2}});
    CHECK(model.Selected().verification == VerificationState::Inactive);
    CHECK(!model.ShouldShowApplyButton());
    CHECK(!model.CanAttach());
}

void TestExplicitDetachEligibilityIsSeparateFromSelectionChange() {
    DeviceSelectionState model;
    model.Refresh(Inventory());
    model.SetApplied(L"mic-A", true);
    model.Select(L"mic-B");
    CHECK(!model.CanDetachSelected());
    CHECK(model.IsApplied(L"mic-A"));
    model.Select(L"mic-A");
    CHECK(model.CanDetachSelected());
}
}

int main() {
    TestNoDefaultSelectionAndSelectionStartsVerification();
    TestStaleVerificationIgnoredAfterSelectionChanges();
    TestRefreshPreservesSelectionAndStartsFreshVerification();
    TestHotPlugMissingAndReturnRequiresFreshVerification();
    TestAppliedBindingSurvivesSelectionSwitchAndClearCaseInsensitively();
    TestButtonVisibilityAndTimeoutSemantics();
    TestExplicitDetachEligibilityIsSeparateFromSelectionChange();
    std::printf("device_selection_state_tests: %s (%d failures)\n",
                failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
