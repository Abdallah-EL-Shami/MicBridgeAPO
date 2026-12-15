#include "platform/windows/windows_endpoint_validator.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmdeviceapi.h>
#include <objbase.h>

namespace micbridge::platform::windows {
namespace {

bool IsHex(wchar_t c) noexcept {
    return (c >= L'0' && c <= L'9') ||
           (c >= L'a' && c <= L'f') ||
           (c >= L'A' && c <= L'F');
}

bool IsCanonicalCaptureId(const std::wstring& id) noexcept {
    // {0.0.1.XXXXXXXX}.{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}
    if (id.size() != 55 || id.compare(0, 7, L"{0.0.1.") != 0 ||
        id[15] != L'}' || id[16] != L'.' || id[17] != L'{')
        return false;
    for (size_t i = 7; i < 15; ++i)
        if (!IsHex(id[i])) return false;
    for (size_t i = 18; i < 55; ++i) {
        if (i == 26 || i == 31 || i == 36 || i == 41) {
            if (id[i] != L'-') return false;
        } else if (i == 54) {
            if (id[i] != L'}') return false;
        } else if (!IsHex(id[i])) {
            return false;
        }
    }
    GUID registry_id{};
    return SUCCEEDED(CLSIDFromString(id.substr(17).c_str(), &registry_id));
}

bool EqualOrdinalIgnoreCase(const std::wstring& a,
                            const std::wstring& b) noexcept {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) {
        wchar_t x = a[i], y = b[i];
        if (x >= L'a' && x <= L'z') x -= (L'a' - L'A');
        if (y >= L'a' && y <= L'z') y -= (L'a' - L'A');
        if (x != y) return false;
    }
    return true;
}

template <typename T>
class ComPtr final {
public:
    ~ComPtr() { if (value_) value_->Release(); }
    T** Put() {
        if (value_) { value_->Release(); value_ = nullptr; }
        return &value_;
    }
    T* Get() const noexcept { return value_; }
private:
    T* value_ = nullptr;
};

} // namespace

bool WindowsEndpointValidator::IsActiveCaptureEndpoint(
    const std::wstring& endpoint_id) {
    if (!IsCanonicalCaptureId(endpoint_id)) return false;

    ComPtr<IMMDeviceEnumerator> enumerator;
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
        CLSCTX_INPROC_SERVER, __uuidof(IMMDeviceEnumerator),
        reinterpret_cast<void**>(enumerator.Put()));
    if (FAILED(hr)) return false;

    ComPtr<IMMDevice> device;
    hr = enumerator.Get()->GetDevice(endpoint_id.c_str(), device.Put());
    if (FAILED(hr) || !device.Get()) return false;

    // Confirm that Core Audio returned exactly the requested canonical
    // endpoint, rather than trusting a stale UI selection or registry key.
    LPWSTR live_id = nullptr;
    hr = device.Get()->GetId(&live_id);
    if (FAILED(hr) || !live_id) {
        if (live_id) CoTaskMemFree(live_id);
        return false;
    }
    const bool same_id = EqualOrdinalIgnoreCase(endpoint_id, live_id);
    CoTaskMemFree(live_id);
    if (!same_id) return false;

    DWORD state = 0;
    hr = device.Get()->GetState(&state);
    return SUCCEEDED(hr) && state == DEVICE_STATE_ACTIVE;
}

} // namespace micbridge::platform::windows
