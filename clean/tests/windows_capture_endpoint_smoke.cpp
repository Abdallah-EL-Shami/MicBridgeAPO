#include "device/capture_endpoint_enumerator.h"
#include "platform/windows/windows_endpoint_validator.h"
#include <mmdeviceapi.h>
#include <objbase.h>

#include <iostream>
#include <vector>

int main() {
    const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(init)) {
        std::cerr << "COM initialization failed: " << std::hex << init << "\n";
        return 1;
    }

    std::vector<micbridge::device::CaptureEndpoint> endpoints;
    const HRESULT hr = micbridge::device::EnumerateCaptureEndpoints(
        DEVICE_STATE_ACTIVE | DEVICE_STATE_DISABLED |
        DEVICE_STATE_NOTPRESENT | DEVICE_STATE_UNPLUGGED,
        &endpoints);

    if (FAILED(hr)) {
        CoUninitialize();
        std::cerr << "Capture endpoint enumeration failed: " << std::hex << hr << "\n";
        return 2;
    }

    for (const auto& endpoint : endpoints) {
        if (endpoint.id.empty() || endpoint.friendly_name.empty()) {
            std::cerr << "Enumerator returned an endpoint without an ID or name.\n";
            return 3;
        }
    }

    std::cout << "Enumerated " << endpoints.size()
              << " capture endpoint(s); no device settings were changed.\n";
    return 0;
}
