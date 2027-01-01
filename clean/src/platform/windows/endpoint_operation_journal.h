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
    bool Begin(const std::wstring& endpoint_id,
               device::EndpointOperationKind kind,
               device::EndpointOperationIntent* intent) override;
    bool BeginRecovery(const std::wstring& endpoint_id,
                       device::EndpointOperationKind recovery_kind,
                       device::EndpointOperationIntent* intent) override;
    bool UpdateStage(const std::wstring& endpoint_id,
                     const std::wstring& operation_id,
                     device::EndpointOperationStage expected_stage,
                     device::EndpointOperationStage next_stage) override;
    bool LoadPendingRecords(
        std::vector<device::EndpointOperationIntent>* intents) const override;
    bool Complete(const std::wstring& endpoint_id) override;
    bool Complete(const std::wstring& endpoint_id,
                  const std::wstring& operation_id) override;
    bool Complete(const std::wstring& endpoint_id,
                  const std::wstring& operation_id,
                  device::EndpointOperationKind kind,
                  device::EndpointOperationStage stage) override;
    bool LoadPending(std::vector<std::wstring>* endpoint_ids) const;
private:
    bool BeginInternal(const std::wstring& endpoint_id,
                       device::EndpointOperationKind kind,
                       device::EndpointOperationIntent* intent,
                       bool recovery);
    bool PathFor(const std::wstring& endpoint_id, std::wstring* path) const;
    std::wstring state_directory_;
};
}
