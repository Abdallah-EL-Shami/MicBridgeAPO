#include "device/device_selection_state.h"

#include <algorithm>

namespace micbridge::device {
namespace {
wchar_t Fold(wchar_t value) noexcept {
    if (value >= L'a' && value <= L'z') return value - (L'a' - L'A');
    return value;
}

bool EqualId(const std::wstring& a, const std::wstring& b) noexcept {
    if (a.size() != b.size()) return false;
    for (std::size_t i = 0; i < a.size(); ++i)
        if (Fold(a[i]) != Fold(b[i])) return false;
    return true;
}
}

bool DeviceSelectionState::CaseInsensitiveLess::operator()(
    const std::wstring& a, const std::wstring& b) const noexcept {
    const auto count = (std::min)(a.size(), b.size());
    for (std::size_t i = 0; i < count; ++i) {
        const wchar_t x = Fold(a[i]), y = Fold(b[i]);
        if (x != y) return x < y;
    }
    return a.size() < b.size();
}

std::uint64_t DeviceSelectionState::NextRequestId() noexcept {
    const auto value = next_request_id_++;
    if (next_request_id_ == 0) next_request_id_ = 1;
    return value;
}

const DeviceSnapshot* DeviceSelectionState::Find(
    const std::wstring& endpoint_id) const noexcept {
    const auto it = std::find_if(devices_.begin(), devices_.end(),
        [&](const DeviceSnapshot& device) { return EqualId(device.id, endpoint_id); });
    return it == devices_.end() ? nullptr : &*it;
}

std::optional<VerificationRequest> DeviceSelectionState::BeginVerification(
    const DeviceSnapshot& device) {
    selected_.device = device;
    selected_.request_id = NextRequestId();
    selected_.hresult = 0;
    if (device.state != 1) {
        selected_.verification = VerificationState::Inactive;
        selected_.detail = L"The selected capture endpoint is present but not active.";
        return std::nullopt;
    }
    selected_.verification = VerificationState::Pending;
    selected_.detail = L"Verifying selected capture endpoint...";
    return VerificationRequest{selected_.request_id, device.id};
}

std::optional<VerificationRequest> DeviceSelectionState::Refresh(
    const std::vector<DeviceSnapshot>& devices) {
    devices_ = devices;
    if (!selected_id_) return std::nullopt;

    const auto* current = Find(*selected_id_);
    if (!current) {
        selected_.device.reset();
        selected_.verification = VerificationState::Missing;
        selected_.request_id = NextRequestId();
        selected_.hresult = 0;
        selected_.detail = L"The selected capture endpoint is no longer present.";
        return std::nullopt;
    }
    return BeginVerification(*current);
}

std::optional<VerificationRequest> DeviceSelectionState::Select(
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
    return BeginVerification(*device);
}

void DeviceSelectionState::ClearSelection() {
    selected_id_.reset();
    selected_ = {};
}

bool DeviceSelectionState::CompleteVerification(const VerificationResult& result) {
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

bool DeviceSelectionState::MarkVerificationTimedOut(
    std::uint64_t request_id, const std::wstring& endpoint_id) {
    if (!selected_id_ || !EqualId(*selected_id_, endpoint_id) ||
        selected_.request_id != request_id ||
        selected_.verification != VerificationState::Pending)
        return false;
    selected_.verification = VerificationState::TimedOut;
    selected_.detail = L"Endpoint verification timed out.";
    return true;
}

void DeviceSelectionState::SetApplied(const std::wstring& endpoint_id, bool applied) {
    if (applied) applied_[endpoint_id] = true;
    else applied_.erase(endpoint_id);
}

bool DeviceSelectionState::IsApplied(const std::wstring& endpoint_id) const {
    const auto it = applied_.find(endpoint_id);
    return it != applied_.end() && it->second;
}

std::vector<std::wstring> DeviceSelectionState::AppliedEndpoints() const {
    std::vector<std::wstring> result;
    result.reserve(applied_.size());
    for (const auto& item : applied_)
        if (item.second) result.push_back(item.first);
    return result;
}

bool DeviceSelectionState::ShouldShowApplyButton() const noexcept {
    if (!selected_id_) return false;
    return selected_.verification == VerificationState::Verified ||
           selected_.verification == VerificationState::TimedOut;
}

bool DeviceSelectionState::CanAttach() const noexcept {
    return selected_id_ && selected_.device &&
           selected_.verification == VerificationState::Verified &&
           !IsApplied(*selected_id_);
}

bool DeviceSelectionState::CanDetachSelected() const noexcept {
    return selected_id_ && IsApplied(*selected_id_);
}

} // namespace micbridge::device
