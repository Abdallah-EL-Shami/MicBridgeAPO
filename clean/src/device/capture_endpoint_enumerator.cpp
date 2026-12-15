#include "device/capture_endpoint_enumerator.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmdeviceapi.h>
#include <functiondiscoverykeys_devpkey.h>
#include <propvarutil.h>

#include <utility>

namespace micbridge::device {
namespace {

template <typename T>
class ComPtr final {
public:
    ComPtr() = default;
    ~ComPtr() { reset(); }
    ComPtr(const ComPtr&) = delete;
    ComPtr& operator=(const ComPtr&) = delete;

    T** put() {
        reset();
        return &value_;
    }
    T* get() const noexcept { return value_; }
    T* operator->() const noexcept { return value_; }

private:
    void reset() noexcept {
        if (value_) {
            value_->Release();
            value_ = nullptr;
        }
    }
    T* value_ = nullptr;
};

std::wstring ReadFriendlyName(IMMDevice* device) {
    if (!device) return {};
    ComPtr<IPropertyStore> store;
    if (FAILED(device->OpenPropertyStore(STGM_READ, store.put()))) return {};

    PROPVARIANT value;
    PropVariantInit(&value);
    std::wstring name;
    if (SUCCEEDED(store->GetValue(PKEY_Device_FriendlyName, &value)) &&
        value.vt == VT_LPWSTR && value.pwszVal) {
        name.assign(value.pwszVal);
    }
    PropVariantClear(&value);
    return name;
}

} // namespace

HRESULT EnumerateCaptureEndpoints(DWORD state_mask,
                                  std::vector<CaptureEndpoint>* endpoints) noexcept {
    if (!endpoints) return E_POINTER;
    endpoints->clear();

    ComPtr<IMMDeviceEnumerator> enumerator;
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  __uuidof(IMMDeviceEnumerator),
                                  reinterpret_cast<void**>(enumerator.put()));
    if (FAILED(hr)) return hr;

    ComPtr<IMMDeviceCollection> collection;
    hr = enumerator->EnumAudioEndpoints(eCapture, state_mask, collection.put());
    if (FAILED(hr)) return hr;

    UINT count = 0;
    hr = collection->GetCount(&count);
    if (FAILED(hr)) return hr;

    try {
        endpoints->reserve(count);
        for (UINT index = 0; index < count; ++index) {
            ComPtr<IMMDevice> device;
            hr = collection->Item(index, device.put());
            if (FAILED(hr)) {
                endpoints->clear();
                return hr;
            }

            LPWSTR raw_id = nullptr;
            hr = device->GetId(&raw_id);
            if (FAILED(hr) || !raw_id) {
                if (raw_id) CoTaskMemFree(raw_id);
                endpoints->clear();
                return FAILED(hr) ? hr : E_UNEXPECTED;
            }

            CaptureEndpoint endpoint;
            endpoint.id.assign(raw_id);
            CoTaskMemFree(raw_id);

            DWORD state = 0;
            hr = device->GetState(&state);
            if (FAILED(hr)) {
                endpoints->clear();
                return hr;
            }
            endpoint.state = state;
            endpoint.friendly_name = ReadFriendlyName(device.get());
            if (endpoint.friendly_name.empty()) endpoint.friendly_name = endpoint.id;
            endpoints->push_back(std::move(endpoint));
        }
    } catch (...) {
        endpoints->clear();
        return E_OUTOFMEMORY;
    }

    return S_OK;
}

} // namespace micbridge::device
