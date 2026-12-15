#include "ui/device_selection_model.h"

#include <algorithm>

namespace micbridge::ui {
namespace {
bool EqualId(const std::wstring& a, const std::wstring& b) noexcept {
    if (a.size() != b.size()) return false;
    for (std::size_t i = 0; i < a.size(); ++i) {
        wchar_t x = a[i], y = b[i];
        if (x >= L'a' && x <= L'z') x -= (L'a' - L'A');
        if (y >= L'a' && y <= L'z') y -= (L'a' - L'A');
        if (x != y) return false;
    }
    return true;
}
}

std::uint64_t DeviceSelectionModel::NextRequestId() noexcept {
    const auto value = next_request_id_++;
    if (next_request_id_ == 0) next_request_id_ = 1;
    return value;
}

const DeviceSnapshot* DeviceSelectionModel::Find(
    const std::wstring& endpoint_id) const noexcept {
    const auto it = std::find_if(devices_.begin(), devices_.end(),
        [&](const DeviceSnapshot& device) { return EqualId(device.id, endpoint_id); });
    return it == devices_.end() ? nullptr : &*it;
}

void DeviceSelectionModel::Refresh(const std::vector<DeviceSnapshot>& devices) {
    devices_ = devices;
    if (!selected_id_) return;

    const auto* current = Find(*selected_id_);
    if (!current) {
        selected_.device.reset();
        selected_.verification = VerificationState::Missing;
        selected_.request_id = NextRequestId();
        selected_.hresult = 0;
        selected_.detail = L"The selected capture endpoint is no longer present.";
        return;
    }

    selected_.device = *current;
    if (current->state != 1) {
        selected_.verification = VerificationState::Inactive;
        selected_.request_id = NextRequestId();
        selected_.hresult = 0;
        selected_.detail = L"The selected capture endpoint is present but not active.";
        return;
    }

    // Inventory refresh does not turn a previous verification into a fresh one.
    // The caller should call Select again to request a new live verification.
    if (selected_.verification == VerificationState::Missing ||
        selected_.verification == VerificationState::Inactive) {
        selected_.verification = VerificationState::Pending;
        selected_.request_id = NextRequestId();
        selected_.hresult = 0;
        selected_.detail = L"Endpoint returned; live verification is required.";
    }
}

std::optional<VerificationRequest> DeviceSelectionModel::Select(
    const std::wstring& endpoint_id) {
    selected_id_ = endpoint_id;
    selected_ = {};
    const auto* device = Find(endpoint_id);
    if (!device) {
        selected_.verification = VerificationState::Missing;
        selected_.request_id = NextRequestId();
        selected_.detail = L"Selected capture endpoint was not found in the latest inventory.";
        return std::nullopt;
    }

    selected_.device = *device;
    selected_.request_id = NextRequestId();
    if (device->state != 1) {
        selected_.verification = VerificationState::Inactive;
        selected_.detail = L"Selected capture endpoint is not active.";
        return std::nullopt;
    }

    selected_.verification = VerificationState::Pending;
    selected_.detail = L"Verifying selected capture endpoint...";
    return VerificationRequest{selected_.request_id, endpoint_id};
}

void DeviceSelectionModel::ClearSelection() {
    selected_id_.reset();
    selected_ = {};
}

bool DeviceSelectionModel::CompleteVerification(const VerificationResult& result) {
    if (!selected_id_ || !EqualId(*selected_id_, result.endpoint_id) ||
        result.request_id != selected_.request_id ||
        selected_.verification != VerificationState::Pending)
        return false;

    const auto* live = Find(*selected_id_);
    if (!live || live->state != 1) {
        selected_.device = live ? std::optional<DeviceSnapshot>(*live) : std::nullopt;
        selected_.verification = live ? VerificationState::Inactive : VerificationState::Missing;
        selected_.hresult = result.hresult;
        selected_.detail = live ? L"Endpoint is no longer active." :
                                  L"Endpoint disappeared during verification.";
        return true;
    }

    selected_.verification = result.state;
    selected_.hresult = result.hresult;
    selected_.detail = result.detail;
    selected_.device = *live;
    return true;
}

bool DeviceSelectionModel::MarkVerificationTimedOut(
    std::uint64_t request_id, const std::wstring& endpoint_id) {
    if (!selected_id_ || !EqualId(*selected_id_, endpoint_id) ||
        selected_.request_id != request_id ||
        selected_.verification != VerificationState::Pending)
        return false;
    selected_.verification = VerificationState::TimedOut;
    selected_.detail = L"Endpoint verification timed out.";
    return true;
}

void DeviceSelectionModel::SetApplied(const std::wstring& endpoint_id, bool applied) {
    if (applied) applied_[endpoint_id] = true;
    else applied_.erase(endpoint_id);
}

bool DeviceSelectionModel::IsApplied(const std::wstring& endpoint_id) const {
    return applied_.find(endpoint_id) != applied_.end();
}

std::vector<std::wstring> DeviceSelectionModel::AppliedEndpoints() const {
    std::vector<std::wstring> result;
    result.reserve(applied_.size());
    for (const auto& item : applied_) result.push_back(item.first);
    return result;
}

bool DeviceSelectionModel::CanAttach() const noexcept {
    return selected_id_ && selected_.device &&
           selected_.verification == VerificationState::Verified &&
           !IsApplied(*selected_id_);
}

bool DeviceSelectionModel::CanDetachSelected() const noexcept {
    return selected_id_ && IsApplied(*selected_id_);
}

} // namespace micbridge::ui
