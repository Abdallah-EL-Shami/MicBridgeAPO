#pragma once
#ifndef _WIN32
#error "Endpoint baseline storage is available only on Windows."
#endif
#include "device/endpoint_binding_manager.h"
#include <string>
namespace micbridge::platform::windows {
class FileEndpointBaselineStore final : public device::IEndpointBaselineStore {
public:
    explicit FileEndpointBaselineStore(std::wstring state_directory);
    bool Load(const std::wstring& device_id,
              std::optional<device::EndpointBaseline>* baseline) override;
    bool SaveIfAbsent(const std::wstring& device_id,
                      const device::EndpointBaseline& baseline) override;
private:
    std::wstring state_directory_;
};
}
