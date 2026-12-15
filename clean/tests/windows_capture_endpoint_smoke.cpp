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

    micbridge::platform::windows::WindowsEndpointValidator validator;
    if (validator.IsActiveCaptureEndpoint(L"not-a-capture-endpoint")) {
        CoUninitialize();
        std::cerr << "Validator accepted a malformed endpoint ID.\n";
        return 3;
    }

    size_t active_validated = 0;
    for (const auto& endpoint : endpoints) {
        if (endpoint.id.empty() || endpoint.friendly_name.empty()) {
            CoUninitialize();
            std::cerr << "Enumerator returned an endpoint without an ID or name.\n";
            return 4;
        }
        if (endpoint.state == DEVICE_STATE_ACTIVE) {
            if (!validator.IsActiveCaptureEndpoint(endpoint.id)) {
                CoUninitialize();
                std::cerr << "Live validator rejected an enumerated active capture endpoint.\n";
                return 5;
            }
            ++active_validated;
        }
    }

    CoUninitialize();
    std::cout << "Enumerated " << endpoints.size()
              << " capture endpoint(s); live-validated " << active_validated
              << " active endpoint(s); no device settings were changed.\n";
    return 0;
}
