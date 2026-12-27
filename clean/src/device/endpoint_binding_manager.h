#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace micbridge::device {

inline constexpr wchar_t kMicBridgeClsid[] =
    L"{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
inline constexpr wchar_t kKsNodeTypeAny[] =
    L"{00000000-0000-0000-0000-000000000000}";
inline constexpr wchar_t kFxAssociationValue[] =
    L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0";
inline constexpr wchar_t kFxEndpointEffectValue[] =
    L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7";
inline constexpr wchar_t kCompositeFxValue[] =
    L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15";

enum class RegistryValueKind { String, MultiString };

struct RegistryValue {
    RegistryValueKind kind = RegistryValueKind::String;
    std::wstring string_value;
    std::vector<std::wstring> multi_string_value;
};

struct RegistryKeySecuritySnapshot {
    bool captured = false;
    // Opaque SECURITY_DESCRIPTOR bytes in self-relative form. The Windows
    // adapter validates the descriptor before applying it to a live key.
    std::vector<std::uint8_t> self_relative_descriptor;
};

struct EndpointBaseline {
    bool fx_key_existed = false;
    RegistryKeySecuritySnapshot device_key_security;
    RegistryKeySecuritySnapshot fx_key_security;
    std::optional<RegistryValue> endpoint_effect;
    std::optional<RegistryValue> association;
    std::optional<RegistryValue> composite_fx;
};

class IEndpointRegistry {
public:
    virtual ~IEndpointRegistry() = default;
    virtual bool FxKeyExists(const std::wstring& device_id, bool* exists) = 0;
    // Captures owner, group and DACL for the endpoint parent or FxProperties.
    // A missing FxProperties key is a successful empty snapshot.
    virtual bool CaptureKeySecurity(const std::wstring& device_id, bool fx_key,
                                    RegistryKeySecuritySnapshot* snapshot) = 0;
    virtual bool ReadValue(const std::wstring& device_id,
                           const std::wstring& value_name,
                           std::optional<RegistryValue>* value) = 0;
    virtual bool WriteValue(const std::wstring& device_id,
                            const std::wstring& value_name,
                            const RegistryValue& value) = 0;
    virtual bool DeleteValue(const std::wstring& device_id,
                             const std::wstring& value_name) = 0;
    // Must remove the key only if it is empty (no values and no subkeys).
    virtual bool RemoveFxKeyIfEmpty(const std::wstring& device_id) = 0;
};

class IEndpointBaselineStore {
public:
    virtual ~IEndpointBaselineStore() = default;
    virtual bool Load(const std::wstring& device_id,
                      std::optional<EndpointBaseline>* baseline) = 0;
    // Save must fail rather than replace an existing baseline.
    virtual bool SaveIfAbsent(const std::wstring& device_id,
                              const EndpointBaseline& baseline) = 0;
};

enum class BindingResult {
    Success,
    InvalidArgument,
    RegistryFailure,
    BaselineFailure,
    UnexpectedRegistryType
};

class IEndpointOperationJournal {
public:
    virtual ~IEndpointOperationJournal() = default;
    // Persist intent before the first registry mutation. A pending record is
    // recovered conservatively by restoring the endpoint baseline.
    virtual bool Begin(const std::wstring& endpoint_id) = 0;
    virtual bool Complete(const std::wstring& endpoint_id) = 0;
};

class IEndpointValidator {
public:
    virtual ~IEndpointValidator() = default;
    // Must re-query the live endpoint state immediately before any registry write.
    virtual bool IsActiveCaptureEndpoint(const std::wstring& endpoint_id) = 0;
};

class EndpointBindingManager final {
public:
    EndpointBindingManager(IEndpointRegistry& registry,
                           IEndpointBaselineStore& baselines,
                           IEndpointValidator& validator,
                           IEndpointOperationJournal* journal = nullptr) noexcept;

    BindingResult Attach(const std::wstring& device_id);
    BindingResult Detach(const std::wstring& device_id);

private:
    IEndpointRegistry& registry_;
    IEndpointBaselineStore& baselines_;
    IEndpointValidator& validator_;
    IEndpointOperationJournal* journal_;
};

} // namespace micbridge::device
