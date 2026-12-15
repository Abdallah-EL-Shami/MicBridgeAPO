#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace micbridge::ui {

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

class DeviceSelectionModel final {
public:
    // Refresh is observational. It never attaches or detaches an endpoint.
    // The previous selection is preserved when it remains in the inventory.
    void Refresh(const std::vector<DeviceSnapshot>& devices);

    // Selection starts a new verification generation for the exact endpoint.
    std::optional<VerificationRequest> Select(const std::wstring& endpoint_id);
    void ClearSelection();

    // Results from old requests, old selections, or a different endpoint are ignored.
    bool CompleteVerification(const VerificationResult& result);
    bool MarkVerificationTimedOut(std::uint64_t request_id,
                                  const std::wstring& endpoint_id);

    const std::vector<DeviceSnapshot>& Devices() const noexcept { return devices_; }
    const SelectedDeviceState& Selected() const noexcept { return selected_; }
    const std::optional<std::wstring>& SelectedEndpointId() const noexcept {
        return selected_id_;
    }

    // Applied endpoints are tracked independently from the current UI selection.
    void SetApplied(const std::wstring& endpoint_id, bool applied);
    bool IsApplied(const std::wstring& endpoint_id) const;
    std::vector<std::wstring> AppliedEndpoints() const;

    bool CanAttach() const noexcept;
    bool CanDetachSelected() const noexcept;

private:
    const DeviceSnapshot* Find(const std::wstring& endpoint_id) const noexcept;
    std::uint64_t NextRequestId() noexcept;

    std::vector<DeviceSnapshot> devices_;
    std::optional<std::wstring> selected_id_;
    SelectedDeviceState selected_;
    std::map<std::wstring, bool> applied_;
    std::uint64_t next_request_id_ = 1;
};

} // namespace micbridge::ui
