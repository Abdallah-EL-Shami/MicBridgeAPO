#pragma once
#ifndef _WIN32
#error "Endpoint operation journal is available only on Windows."
#endif
#include "device/endpoint_binding_manager.h"
#include <string>
#include <vector>

namespace micbridge::platform::windows {
class FileEndpointOperationJournal final : public device::IEndpointOperationJournal {
public:
    explicit FileEndpointOperationJournal(std::wstring state_directory);
    bool Begin(const std::wstring& endpoint_id) override;
    bool Complete(const std::wstring& endpoint_id) override;
    bool LoadPending(std::vector<std::wstring>* endpoint_ids) const;
private:
    bool PathFor(const std::wstring& endpoint_id, std::wstring* path) const;
    std::wstring state_directory_;
};
}
