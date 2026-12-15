#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace micbridge::device {

enum class VerificationState {
    None,
    Pending,
    Verified,
    Inactive,
    Missing,
    Failed,
    TimedOut
};

struct DeviceSnapshot {
    std::wstring id;
    std::wstring name;
    std::uint32_t state = 0;
};

struct VerificationResult {
    std::uint64_t request_id = 0;
    std::wstring endpoint_id;
    VerificationState state = VerificationState::Failed;
    std::int32_t hresult = 0;
    std::wstring detail;
};

struct VerificationRequest {
    std::uint64_t request_id = 0;
    std::wstring endpoint_id;
};

struct SelectedDeviceState {
    std::optional<DeviceSnapshot> device;
    VerificationState verification = VerificationState::None;
    std::uint64_t request_id = 0;
    std::int32_t hresult = 0;
    std::wstring detail;
};

class DeviceSelectionState final {
public:
    // Mirrors the legacy Refresh-Devices behavior: retain the selected ID,
    // invalidate old verification, and request a fresh check when active.
    // This is discovery/verification only; it never changes Windows bindings.
    std::optional<VerificationRequest> Refresh(
        const std::vector<DeviceSnapshot>& devices);

    // A checkbox selection is single-select and starts verification for that ID.
    std::optional<VerificationRequest> Select(const std::wstring& endpoint_id);
    void ClearSelection();

    // Ignore stale results whose request ID or endpoint ID no longer matches.
    bool CompleteVerification(const VerificationResult& result);
    bool MarkVerificationTimedOut(std::uint64_t request_id,
                                  const std::wstring& endpoint_id);

    const std::vector<DeviceSnapshot>& Devices() const noexcept { return devices_; }
    const SelectedDeviceState& Selected() const noexcept { return selected_; }
    const std::optional<std::wstring>& SelectedEndpointId() const noexcept {
        return selected_id_;
    }

    // Applied endpoints are independent of the current checkbox selection.
    void SetApplied(const std::wstring& endpoint_id, bool applied);
    bool IsApplied(const std::wstring& endpoint_id) const;
    std::vector<std::wstring> AppliedEndpoints() const;

    // Legacy button behavior: hidden with no selection/during verification;
    // visible after a result is available, including timeout (disabled).
    bool ShouldShowApplyButton() const noexcept;
    bool CanAttach() const noexcept;
    bool CanDetachSelected() const noexcept;

private:
    struct CaseInsensitiveLess {
        bool operator()(const std::wstring& a, const std::wstring& b) const noexcept;
    };

    const DeviceSnapshot* Find(const std::wstring& endpoint_id) const noexcept;
    std::uint64_t NextRequestId() noexcept;
    std::optional<VerificationRequest> BeginVerification(
        const DeviceSnapshot& device);

    std::vector<DeviceSnapshot> devices_;
    std::optional<std::wstring> selected_id_;
    SelectedDeviceState selected_;
    std::map<std::wstring, bool, CaseInsensitiveLess> applied_;
    std::uint64_t next_request_id_ = 1;
};

} // namespace micbridge::device
