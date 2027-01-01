#include "platform/windows/windows_endpoint_registry.h"
#include "platform/windows/registry_ownership_transaction.h"
#include "device/endpoint_binding_manager.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <sddl.h>

#include <cstdio>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace {
using namespace micbridge::platform::windows;
using namespace micbridge::device;

int failures = 0;
void Check(bool condition, const char* message) {
    if (!condition) {
        std::printf("FAIL: %s\n", message);
        ++failures;
    }
}

std::vector<std::uint8_t> MakeDescriptor() {
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"O:SYG:SYD:(A;;KA;;;SY)", SDDL_REVISION_1,
            &descriptor, nullptr))
        return {};
    const DWORD length = GetSecurityDescriptorLength(descriptor);
    std::vector<std::uint8_t> bytes(
        reinterpret_cast<std::uint8_t*>(descriptor),
        reinterpret_cast<std::uint8_t*>(descriptor) + length);
    LocalFree(descriptor);
    return bytes;
}


std::vector<std::uint8_t> MakeCurrentUserDescriptor() {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return {};
    DWORD user_bytes = 0, group_bytes = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &user_bytes);
    GetTokenInformation(token, TokenPrimaryGroup, nullptr, 0, &group_bytes);
    if (user_bytes == 0 || group_bytes == 0) {
        CloseHandle(token);
        return {};
    }
    std::vector<std::uint8_t> user_buffer(user_bytes);
    std::vector<std::uint8_t> group_buffer(group_bytes);
    const bool read_user = GetTokenInformation(
        token, TokenUser, user_buffer.data(), user_bytes, &user_bytes) != FALSE;
    const bool read_group = GetTokenInformation(
        token, TokenPrimaryGroup, group_buffer.data(), group_bytes, &group_bytes) != FALSE;
    CloseHandle(token);
    if (!read_user || !read_group) return {};
    LPWSTR user_sid = nullptr;
    LPWSTR group_sid = nullptr;
    const auto* user = reinterpret_cast<const TOKEN_USER*>(user_buffer.data());
    const auto* group = reinterpret_cast<const TOKEN_PRIMARY_GROUP*>(group_buffer.data());
    if (!ConvertSidToStringSidW(user->User.Sid, &user_sid) ||
        !ConvertSidToStringSidW(group->PrimaryGroup, &group_sid)) {
        if (user_sid) LocalFree(user_sid);
        if (group_sid) LocalFree(group_sid);
        return {};
    }
    const std::wstring sddl = L"O:" + std::wstring(user_sid) +
        L"G:" + std::wstring(group_sid) +
        L"D:(A;;KA;;;" + std::wstring(user_sid) + L")";
    LocalFree(user_sid);
    LocalFree(group_sid);
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr))
        return {};
    const DWORD length = GetSecurityDescriptorLength(descriptor);
    std::vector<std::uint8_t> bytes(
        reinterpret_cast<std::uint8_t*>(descriptor),
        reinterpret_cast<std::uint8_t*>(descriptor) + length);
    LocalFree(descriptor);
    return bytes;
}

struct FakeState {
    std::vector<int> fx_factory_results;
    size_t fx_factory_index = 0;
    int parent_factory_calls = 0;
    int parent_restore_calls = 0;
    int fx_restore_calls = 0;
    std::vector<std::uint8_t> expected_fx_descriptor;
    std::vector<std::uint8_t> received_fx_descriptor;
} state;

class FakeOverride final : public IRegistrySecurityOverride {
public:
    FakeOverride(bool is_active, bool has_handle, bool is_parent)
        : active_(is_active), has_handle_(has_handle), parent_(is_parent) {}

    bool active() const noexcept override { return active_; }
    bool has_target_handle() const noexcept override { return has_handle_; }
    DWORD error() const noexcept override {
        return has_handle_ ? ERROR_SUCCESS : ERROR_ACCESS_DENIED;
    }
    DWORD failure_stage() const noexcept override { return 1; }
    bool adjust_returned_true() const noexcept override { return true; }
    DWORD adjust_last_error() const noexcept override { return ERROR_SUCCESS; }

    bool RestoreTo(const std::vector<std::uint8_t>& descriptor) noexcept override {
        ++state.fx_restore_calls;
        state.received_fx_descriptor = descriptor;
        return has_handle_ && descriptor == state.expected_fx_descriptor;
    }

    bool RestoreToWithInheritance(
        const std::vector<std::uint8_t>&) noexcept override {
        ++state.parent_restore_calls;
        return has_handle_ && parent_;
    }

private:
    bool active_;
    bool has_handle_;
    bool parent_;
};

std::unique_ptr<IRegistrySecurityOverride> CreateFakeOverride(
    HKEY, const std::wstring& path, bool) {
    if (path.size() >= 12 &&
        path.compare(path.size() - 12, 12, L"FxProperties") == 0) {
        if (state.fx_factory_index >= state.fx_factory_results.size())
            return std::make_unique<FakeOverride>(false, false, false);
        const int result = state.fx_factory_results[state.fx_factory_index++];
        if (result == 0)
            return std::make_unique<FakeOverride>(false, false, false);
        return std::make_unique<FakeOverride>(true, true, false);
    }
    ++state.parent_factory_calls;
    return std::make_unique<FakeOverride>(true, true, true);
}

bool FakeFxKeyExists(const std::wstring&, bool* exists) noexcept {
    if (!exists) return false;
    *exists = true;
    return true;
}

class FakeBaselineStore final : public IEndpointBaselineStore {
public:
    explicit FakeBaselineStore(EndpointBaseline baseline)
        : baseline_(std::move(baseline)) {}
    bool Load(const std::wstring&, std::optional<EndpointBaseline>* baseline) override {
        if (!baseline) return false;
        *baseline = baseline_;
        return true;
    }
    bool SaveIfAbsent(const std::wstring&, const EndpointBaseline&) override {
        return true;
    }
private:
    EndpointBaseline baseline_;
};

class FakeValidator final : public IEndpointValidator {
public:
    bool IsActiveCaptureEndpoint(const std::wstring&) override { return true; }
};

class FakeJournal final : public IEndpointOperationJournal {
public:
    bool pending = false;
    EndpointOperationIntent pending_intent;
    int begin_calls = 0;
    int complete_calls = 0;

    bool Begin(const std::wstring& endpoint) override {
        EndpointOperationIntent intent;
        intent.endpoint_id = endpoint;
        intent.kind = EndpointOperationKind::Unspecified;
        return BeginRecord(intent, nullptr);
    }

    bool Begin(const std::wstring& endpoint, EndpointOperationKind kind,
               EndpointOperationIntent* intent) override {
        EndpointOperationIntent record;
        record.endpoint_id = endpoint;
        record.operation_id = L"{22222222-2222-2222-2222-222222222222}";
        record.temporary_key_name = L"MBAPO-Txn-" + record.operation_id;
        record.kind = kind;
        record.stage = EndpointOperationStage::IntentPersisted;
        return BeginRecord(record, intent);
    }

    bool BeginRecovery(const std::wstring& endpoint,
                       EndpointOperationKind recovery_kind,
                       EndpointOperationIntent* intent) override {
        ++begin_calls;
        if (pending) {
            if (pending_intent.endpoint_id != endpoint ||
                (pending_intent.kind != EndpointOperationKind::Attach &&
                 pending_intent.kind != EndpointOperationKind::Detach))
                return false;
            if (intent) *intent = pending_intent;
            return true;
        }
        EndpointOperationIntent record;
        record.endpoint_id = endpoint;
        record.operation_id = L"{22222222-2222-2222-2222-222222222222}";
        record.temporary_key_name = L"MBAPO-Txn-" + record.operation_id;
        record.kind = recovery_kind;
        record.stage = EndpointOperationStage::IntentPersisted;
        pending = true;
        pending_intent = record;
        if (intent) *intent = record;
        return true;
    }

    bool LoadPendingRecords(
        std::vector<EndpointOperationIntent>* intents) const override {
        if (!intents) return false;
        intents->clear();
        if (pending) intents->push_back(pending_intent);
        return true;
    }

    bool UpdateStage(const std::wstring& endpoint, const std::wstring& operation_id,
                     EndpointOperationStage expected_stage,
                     EndpointOperationStage next_stage) override {
        if (!pending || pending_intent.endpoint_id != endpoint ||
            pending_intent.operation_id != operation_id ||
            pending_intent.stage != expected_stage ||
            next_stage < expected_stage ||
            (next_stage != expected_stage &&
             static_cast<std::uint32_t>(next_stage) !=
                 static_cast<std::uint32_t>(expected_stage) + 1u))
            return false;
        pending_intent.stage = next_stage;
        return true;
    }
    bool Complete(const std::wstring& endpoint) override {
        ++complete_calls;
        if (!pending || pending_intent.endpoint_id != endpoint ||
            !pending_intent.operation_id.empty()) return false;
        pending = false;
        pending_intent = {};
        return true;
    }

    bool Complete(const std::wstring& endpoint,
                  const std::wstring& operation_id) override {
        ++complete_calls;
        if (!pending || pending_intent.endpoint_id != endpoint ||
            pending_intent.operation_id != operation_id) return false;
        pending = false;
        pending_intent = {};
        return true;
    }
    bool Complete(const std::wstring& endpoint, const std::wstring& operation_id,
                  EndpointOperationKind kind, EndpointOperationStage stage) override {
        if (!pending || pending_intent.kind != kind ||
            pending_intent.stage != stage) return false;
        return Complete(endpoint, operation_id);
    }

private:
    bool BeginRecord(const EndpointOperationIntent& record,
                     EndpointOperationIntent* output) {
        ++begin_calls;
        if (pending) return false;
        pending = true;
        pending_intent = record;
        if (output) *output = record;
        return true;
    }
};

// The real Windows adapter is used only for its Attach security lifecycle.
// All ordinary Registry reads/writes in the manager are isolated in memory.


bool SetTestRegistryStringValue(const std::wstring& path,
                                const wchar_t* value_name,
                                const std::wstring& value) {
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, KEY_SET_VALUE, &key) != ERROR_SUCCESS)
        return false;
    const DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
    const LONG status = RegSetValueExW(key, value_name, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(value.c_str()), bytes);
    RegCloseKey(key);
    return status == ERROR_SUCCESS;
}

std::wstring FxParentPath(const std::wstring& endpoint) {
    return L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture\\" + endpoint.substr(17);
}
std::wstring FxPath(const std::wstring& endpoint) {
    return FxParentPath(endpoint) + L"\\FxProperties";
}
std::wstring OwnershipMarkerPath(const std::wstring& endpoint) {
    return L"SOFTWARE\\MicBridgeAPO\\EndpointOwnership\\" + endpoint.substr(17);
}
bool CreateTestKey(const std::wstring& path, const wchar_t* key_class = nullptr) {
    HKEY key = nullptr;
    const LONG status = RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0,
        const_cast<wchar_t*>(key_class), REG_OPTION_NON_VOLATILE,
        KEY_READ | KEY_WRITE | DELETE, nullptr, &key, nullptr);
    if (key) RegCloseKey(key);
    return status == ERROR_SUCCESS;
}
bool TestKeyExists(const std::wstring& path) {
    HKEY key = nullptr;
    const LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, KEY_READ, &key);
    if (key) RegCloseKey(key);
    return status == ERROR_SUCCESS;
}
LONG rename_owned_target_status = ERROR_GEN_FAILURE;
LONG create_replacement_target_status = ERROR_GEN_FAILURE;
std::wstring renamed_owned_target_path;
LONG security_replacement_rename_status = ERROR_GEN_FAILURE;
LONG security_replacement_create_status = ERROR_GEN_FAILURE;
std::wstring renamed_security_target_path;
std::vector<std::uint8_t> replacement_security_before;

void RenameOwnedTargetAndCreateReplacement(HKEY hive, const std::wstring& target_path) {
    const size_t slash = target_path.find_last_of(L'\\');
    const std::wstring parent = slash == std::wstring::npos
        ? std::wstring() : target_path.substr(0, slash);
    renamed_owned_target_path = parent + L"\\FxProperties.original";
    rename_owned_target_status = RegRenameKey(
        hive, target_path.c_str(), L"FxProperties.original");
    if (rename_owned_target_status != ERROR_SUCCESS) return;

    HKEY replacement = nullptr;
    DWORD disposition = 0;
    create_replacement_target_status = RegCreateKeyExW(
        hive, target_path.c_str(), 0, nullptr, REG_OPTION_NON_VOLATILE,
        KEY_READ | KEY_WRITE, nullptr, &replacement, &disposition);
    if (replacement) RegCloseKey(replacement);
}

bool CaptureRegistrySecurityForTest(HKEY key,
        std::vector<std::uint8_t>* descriptor) {
    if (!key || !descriptor) return false;
    constexpr SECURITY_INFORMATION requested = OWNER_SECURITY_INFORMATION |
        GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
    DWORD bytes = 0;
    LONG status = RegGetKeySecurity(key, requested, nullptr, &bytes);
    if (status != ERROR_INSUFFICIENT_BUFFER || bytes == 0) return false;
    descriptor->resize(bytes);
    status = RegGetKeySecurity(key, requested,
        reinterpret_cast<PSECURITY_DESCRIPTOR>(descriptor->data()), &bytes);
    if (status != ERROR_SUCCESS) {
        descriptor->clear();
        return false;
    }
    descriptor->resize(bytes);
    return true;
}

void ReplaceSecurityTargetAfterHandleOpen(
    HKEY hive, const std::wstring& target_path, HKEY) {
    const size_t slash = target_path.find_last_of(L'\\');
    const std::wstring parent = slash == std::wstring::npos
        ? std::wstring() : target_path.substr(0, slash);
    renamed_security_target_path = parent + L"\\FxProperties.original";
    security_replacement_rename_status =
        RegRenameKey(hive, target_path.c_str(), L"FxProperties.original");
    if (security_replacement_rename_status != ERROR_SUCCESS) return;

    HKEY replacement = nullptr;
    DWORD disposition = 0;
    security_replacement_create_status = RegCreateKeyExW(
        hive, target_path.c_str(), 0, nullptr, REG_OPTION_NON_VOLATILE,
        KEY_READ | KEY_WRITE | READ_CONTROL | WRITE_DAC, nullptr,
        &replacement, &disposition);
    if (security_replacement_create_status == ERROR_SUCCESS && replacement) {
        CaptureRegistrySecurityForTest(replacement, &replacement_security_before);
        RegCloseKey(replacement);
    }
}

bool ReadRegistryStringForTest(const std::wstring& path,
                               const wchar_t* value_name,
                               std::wstring* value) {
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, path.c_str(), 0,
                      KEY_QUERY_VALUE, &key) != ERROR_SUCCESS)
        return false;
    DWORD type = 0, bytes = 0;
    LONG status = RegQueryValueExW(key, value_name, nullptr, &type, nullptr, &bytes);
    if (status != ERROR_SUCCESS || type != REG_SZ || bytes < sizeof(wchar_t) ||
        bytes % sizeof(wchar_t) != 0) {
        RegCloseKey(key);
        return false;
    }
    std::wstring result(bytes / sizeof(wchar_t), L'\0');
    status = RegQueryValueExW(key, value_name, nullptr, &type,
        reinterpret_cast<BYTE*>(result.data()), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) return false;
    if (!result.empty() && result.back() == L'\0') result.pop_back();
    *value = std::move(result);
    return true;
}

void CleanupTestOwnership(const std::wstring& endpoint) {
    const std::wstring target = FxPath(endpoint);
    const std::wstring marker = OwnershipMarkerPath(endpoint);
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0, KEY_SET_VALUE, &key) == ERROR_SUCCESS) {
        RegDeleteValueW(key, L"Owner");
        RegDeleteValueW(key, L"EndpointId");
        RegDeleteValueW(key, L"OperationId");
        RegDeleteValueW(key, L"SchemaVersion");
        RegCloseKey(key);
    }
    RegDeleteKeyW(HKEY_CURRENT_USER, target.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, marker.c_str());
}

class OwnershipRecoveryRegistry final : public IEndpointRegistry {
public:
    explicit OwnershipRecoveryRegistry(WindowsEndpointRegistry& adapter)
        : adapter_(adapter) {}
    bool FxKeyExists(const std::wstring& endpoint, bool* exists) override {
        return adapter_.FxKeyExists(endpoint, exists);
    }
    bool CaptureKeySecurity(const std::wstring&, bool,
                            RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot) return false;
        snapshot->captured = true;
        snapshot->self_relative_descriptor = {1};
        return true;
    }
    bool CaptureFxRegistryTree(const std::wstring& endpoint,
                               EndpointRegistryTreeSnapshot* snapshot) override {
        return adapter_.CaptureFxRegistryTree(endpoint, snapshot);
    }
    bool ReadValue(const std::wstring& endpoint, const std::wstring& name,
                   std::optional<RegistryValue>* value) override {
        return adapter_.ReadValue(endpoint, name, value);
    }
    bool WriteValue(const std::wstring& endpoint, const std::wstring& name,
                    const RegistryValue& value) override {
        return adapter_.WriteValue(endpoint, name, value);
    }
    bool DeleteValue(const std::wstring& endpoint, const std::wstring& name) override {
        return adapter_.DeleteValue(endpoint, name);
    }
    bool RemoveFxKeyIfEmpty(const std::wstring& endpoint) override {
        return adapter_.RemoveFxKeyIfEmpty(endpoint);
    }
    bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&, const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(const std::wstring&, bool,
                            const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
private:
    WindowsEndpointRegistry& adapter_;
};

void TestDetachRecoveryKeepsReplacementFxKeyAndJournalPending() {
    const std::wstring endpoint =
        L"{0.0.1.00000004}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for Detach recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before recovery simulation");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");
    Check(RegDeleteKeyW(HKEY_CURRENT_USER, FxPath(endpoint).c_str()) == ERROR_SUCCESS,
          "remove original owned key while retaining its marker");
    Check(CreateTestKey(FxPath(endpoint)),
          "create foreign replacement key without MicBridge ownership Class");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach recovery must remain incomplete when the live Fx key is a foreign replacement");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "Detach recovery must preserve the foreign replacement and ownership marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "Detach recovery must keep its journal pending while replacement key remains");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

class AdapterBackedRegistry final : public IEndpointRegistry {
public:
    AdapterBackedRegistry(
        WindowsEndpointRegistry& adapter, EndpointBaseline baseline)
        : adapter_(adapter), baseline_(std::move(baseline)) {}

    bool FxKeyExists(const std::wstring&, bool* exists) override {
        if (!exists) return false;
        *exists = true;
        return true;
    }
    bool CaptureKeySecurity(const std::wstring&, bool,
                            RegistryKeySecuritySnapshot* snapshot) override {
        if (!snapshot) return false;
        snapshot->captured = true;
        snapshot->self_relative_descriptor = {1};
        return true;
    }
    bool CaptureFxRegistryTree(const std::wstring&,
                               EndpointRegistryTreeSnapshot* snapshot) override {
        if (!snapshot) return false;
        *snapshot = {};
        snapshot->captured = true;
        RegistryKeyTreeSnapshot root;
        root.exists = true;
        root.values_captured = true;
        for (const auto& entry : values)
            root.values.push_back({entry.first, entry.second});
        snapshot->fx_properties_keys.push_back(std::move(root));
        return true;
    }
    bool ReadValue(const std::wstring&, const std::wstring& name,
                   std::optional<RegistryValue>* value) override {
        if (!value) return false;
        const auto it = values.find(name);
        if (it == values.end()) value->reset();
        else *value = it->second;
        return true;
    }
    bool WriteValue(const std::wstring&, const std::wstring& name,
                    const RegistryValue& value) override {
        values[name] = value;
        return true;
    }
    bool DeleteValue(const std::wstring&, const std::wstring& name) override {
        values.erase(name);
        return true;
    }
    bool RemoveFxKeyIfEmpty(const std::wstring&) override {
        return values.empty();
    }
    bool PrepareAttachSecurity(const std::wstring& endpoint,
                               const EndpointBaseline& baseline) override {
        return adapter_.PrepareAttachSecurity(endpoint, baseline);
    }
    bool PrepareAttachSecurity(const std::wstring& endpoint,
                               const EndpointBaseline& baseline,
                               const EndpointOperationIntent& intent) override {
        return adapter_.PrepareAttachSecurity(endpoint, baseline, intent);
    }
    bool AttachSecurityRestorePending() const noexcept override {
        return adapter_.AttachSecurityRestorePending();
    }
    bool RestoreAttachSecurity(const std::wstring& endpoint,
                               const EndpointBaseline& baseline) override {
        return adapter_.RestoreAttachSecurity(endpoint, baseline);
    }
    bool ValidateSecurityDescriptor(
        const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool PreflightParentSecurityRestore(
        const std::wstring&, const RegistryKeySecuritySnapshot& snapshot) override {
        return snapshot.captured && !snapshot.self_relative_descriptor.empty();
    }
    bool RestoreKeySecurity(const std::wstring& endpoint, bool fx_key,
                            const RegistryKeySecuritySnapshot& snapshot) override {
        if (!snapshot.captured || snapshot.self_relative_descriptor.empty())
            return false;
        // Detach restores the parent first. Route that recovery stage through
        // the real adapter lifecycle so its retained Fx override is retried
        // by EndpointBindingManager, not manually by the test.
        if (!fx_key && adapter_.AttachSecurityRestorePending())
            return adapter_.RestoreAttachSecurity(endpoint, baseline_);
        return true;
    }

private:
    WindowsEndpointRegistry& adapter_;
    EndpointBaseline baseline_;
    std::map<std::wstring, RegistryValue> values;
};



void TestDetachRecoveryKeepsReplacementFxKeyWithDifferentClass() {
    const std::wstring endpoint =
        L"{0.0.1.00000005}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for changed-Class recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before changed-Class simulation");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");
    Check(RegDeleteKeyW(HKEY_CURRENT_USER, FxPath(endpoint).c_str()) == ERROR_SUCCESS,
          "remove original owned key while retaining its marker");
    Check(CreateTestKey(FxPath(endpoint), L"{11111111-2222-3333-4444-555555555555}"),
          "create foreign replacement with a different nonempty Class");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach recovery must reject a replacement carrying a different Class");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "changed-Class replacement and original ownership marker must remain intact");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when replacement Class does not match ownership");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}


void TestDetachRecoveryKeepsOwnedKeyWhenMarkerOperationIdIsTampered() {
    const std::wstring endpoint =
        L"{0.0.1.00000006}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for tampered-marker recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before marker tampering");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");
    Check(SetTestRegistryStringValue(OwnershipMarkerPath(endpoint), L"OperationId",
          L"{99999999-8888-7777-6666-555555555555}"),
          "tamper marker OperationId while retaining original target Class");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject a marker whose OperationId no longer matches target Class");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "tampered marker must not cause deletion of target or marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when marker identity is tampered");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}


void TestDetachRecoveryKeepsOwnedKeyWhenMarkerOperationIdIsMalformed() {
    const std::wstring endpoint =
        L"{0.0.1.00000019}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for malformed OperationId recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before malformed OperationId simulation");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");
    Check(SetTestRegistryStringValue(OwnershipMarkerPath(endpoint), L"OperationId",
          L"not-a-guid"),
          "replace marker OperationId with malformed GUID text");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject a marker whose OperationId is not a valid GUID");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "malformed OperationId must preserve target and ownership marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when marker OperationId is malformed");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenMarkerEndpointIdIsTampered() {
    const std::wstring endpoint =
        L"{0.0.1.00000007}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for endpoint-marker recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before endpoint-marker tampering");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");
    Check(SetTestRegistryStringValue(OwnershipMarkerPath(endpoint), L"EndpointId",
          L"{0.0.1.00000008}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}"),
          "tamper marker EndpointId while retaining original target Class");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject a marker associated with a different endpoint");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "endpoint-mismatched marker must not cause target or marker deletion");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when marker endpoint identity is tampered");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenMarkerSchemaIsUnsupported() {
    const std::wstring endpoint =
        L"{0.0.1.00000009}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for invalid-schema recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before schema tampering");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to simulate unsupported schema");
    if (marker) {
        const DWORD unsupported_schema = 2;
        Check(RegSetValueExW(marker, L"SchemaVersion", 0, REG_DWORD,
              reinterpret_cast<const BYTE*>(&unsupported_schema),
              sizeof(unsupported_schema)) == ERROR_SUCCESS,
              "write unsupported ownership marker schema version");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an unsupported ownership marker schema");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "unsupported marker schema must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when marker schema is unsupported");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenMarkerSchemaTypeIsInvalid() {
    const std::wstring endpoint =
        L"{0.0.1.00000010}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for invalid-schema-type recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before schema type tampering");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to simulate invalid schema value type");
    if (marker) {
        const wchar_t invalid_schema[] = L"1";
        Check(RegSetValueExW(marker, L"SchemaVersion", 0, REG_SZ,
              reinterpret_cast<const BYTE*>(invalid_schema),
              sizeof(invalid_schema)) == ERROR_SUCCESS,
              "replace DWORD schema version with REG_SZ value");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker with a non-DWORD schema value");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "invalid schema value type must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when schema value type is invalid");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenMarkerHasUnexpectedValue() {
    const std::wstring endpoint =
        L"{0.0.1.00000017}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for unexpected marker value");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create owned FxProperties key before adding unexpected marker value");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty owned FxProperties key before adding unexpected marker value");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to add an unexpected value");
    if (marker) {
        const DWORD unexpected = 7;
        Check(RegSetValueExW(marker, L"Unexpected", 0, REG_DWORD,
              reinterpret_cast<const BYTE*>(&unexpected),
              sizeof(unexpected)) == ERROR_SUCCESS,
              "add unexpected value to ownership marker");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker containing an unexpected value");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "unexpected marker value must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when marker contains an unexpected value");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenOwnershipMarkerHasUnexpectedSubkey() {
    const std::wstring endpoint =
        L"{0.0.1.00000018}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for unexpected marker subkey");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create owned FxProperties key before adding unexpected marker subkey");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty owned FxProperties key before adding unexpected marker subkey");

    const std::wstring unexpected_path =
        OwnershipMarkerPath(endpoint) + L"\\Unexpected";
    Check(CreateTestKey(unexpected_path.c_str()),
          "add unexpected subkey to ownership marker");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker containing an unexpected subkey");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)) &&
              TestKeyExists(unexpected_path),
          "unexpected marker subkey must preserve target, marker, and subkey");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when marker contains an unexpected subkey");

    RegDeleteKeyW(HKEY_CURRENT_USER, unexpected_path.c_str());
    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenOwnerMarkerOwnerNameIsTampered() {
    const std::wstring endpoint =
        L"{0.0.1.00000016}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for tampered owner name");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create owned FxProperties key before owner-name tampering");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty owned FxProperties key before owner-name tampering");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to tamper with Owner value");
    if (marker) {
        const wchar_t foreign_owner[] = L"MicBridgeAPO-Other";
        Check(RegSetValueExW(marker, L"Owner", 0, REG_SZ,
              reinterpret_cast<const BYTE*>(foreign_owner),
              sizeof(foreign_owner)) == ERROR_SUCCESS,
              "replace Owner value with a different REG_SZ identity");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject a marker whose Owner identity was changed");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "tampered Owner identity must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when Owner identity is tampered");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenOwnerMarkerTypeIsInvalid() {
    const std::wstring endpoint =
        L"{0.0.1.00000015}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for invalid-owner-type recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before Owner type tampering");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to simulate invalid Owner value type");
    if (marker) {
        const DWORD invalid_owner = 1;
        Check(RegSetValueExW(marker, L"Owner", 0, REG_DWORD,
              reinterpret_cast<const BYTE*>(&invalid_owner),
              sizeof(invalid_owner)) == ERROR_SUCCESS,
              "replace REG_SZ Owner field with REG_DWORD");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker with a non-REG_SZ Owner field");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "invalid Owner value type must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when Owner value type is invalid");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenOwnerMarkerFieldIsMissing() {
    const std::wstring endpoint =
        L"{0.0.1.00000011}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for missing-owner recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before Owner removal");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to remove required Owner field");
    if (marker) {
        Check(RegDeleteValueW(marker, L"Owner") == ERROR_SUCCESS,
              "remove required Owner field from ownership marker");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker missing its required Owner field");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "missing Owner field must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when required Owner field is missing");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenOperationMarkerFieldIsMissing() {
    const std::wstring endpoint =
        L"{0.0.1.00000012}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for missing-operation recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before OperationId removal");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to remove required OperationId field");
    if (marker) {
        Check(RegDeleteValueW(marker, L"OperationId") == ERROR_SUCCESS,
              "remove required OperationId field from ownership marker");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker missing its required OperationId field");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "missing OperationId field must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when required OperationId field is missing");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsOwnedKeyWhenEndpointMarkerFieldIsMissing() {
    const std::wstring endpoint =
        L"{0.0.1.00000013}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for missing-endpoint recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before EndpointId removal");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");

    HKEY marker = nullptr;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str(),
                        0, KEY_SET_VALUE, &marker) == ERROR_SUCCESS,
          "open ownership marker to remove required EndpointId field");
    if (marker) {
        Check(RegDeleteValueW(marker, L"EndpointId") == ERROR_SUCCESS,
              "remove required EndpointId field from ownership marker");
        RegCloseKey(marker);
    }

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject an ownership marker missing its required EndpointId field");
    Check(TestKeyExists(FxPath(endpoint)) &&
              TestKeyExists(OwnershipMarkerPath(endpoint)),
          "missing EndpointId field must preserve target and marker");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when required EndpointId field is missing");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestDetachRecoveryKeepsTargetWhenOwnershipMarkerIsMissing() {
    const std::wstring endpoint =
        L"{0.0.1.00000014}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU endpoint parent for missing-marker recovery");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue temporary;
    temporary.kind = RegistryValueKind::String;
    temporary.native_type = REG_SZ;
    temporary.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", temporary),
          "create original owned FxProperties key before marker removal");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty original owned FxProperties key");
    Check(RegDeleteKeyW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str()) ==
              ERROR_SUCCESS,
          "remove ownership marker while retaining target Class");

    EndpointBaseline baseline;
    baseline.fx_key_existed = false;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor = {1};
    baseline.fx_key_security.captured = true;
    FakeBaselineStore baselines(baseline);
    FakeValidator validator;
    FakeJournal journal;
    OwnershipRecoveryRegistry registry(adapter);
    EndpointBindingManager manager(registry, baselines, validator, &journal);

    Check(manager.Detach(endpoint) == BindingResult::RegistryFailure,
          "Detach must reject a target whose ownership marker is missing even when Class remains");
    Check(TestKeyExists(FxPath(endpoint)) &&
              !TestKeyExists(OwnershipMarkerPath(endpoint)),
          "missing marker must preserve the target key without recreating or deleting it");
    Check(journal.pending && journal.begin_calls == 1 &&
              journal.complete_calls == 0,
          "journal must remain pending when ownership marker is missing");

    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestBaselineClassTemporaryKeyPublicationPreservesClassAndRejectsReplacement() {
    const std::wstring endpoint =
        L"{0.0.1.00000021}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    const std::wstring operation =
        L"{33333333-3333-3333-3333-333333333333}";
    const std::wstring original_class = L"WindowsOriginalFxClass";
    const std::wstring parent = FxParentPath(endpoint);
    const std::wstring temporary = parent + L"\\MBAPO-Txn-" + operation;
    const std::wstring marker = OwnershipMarkerPath(endpoint);
    const std::wstring published = FxPath(endpoint);
    Check(CreateTestKey(parent),
          "create isolated parent for baseline-class temporary publication");

    HKEY created = nullptr;
    LONG status = CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &created);
    Check(status == ERROR_SUCCESS && created != nullptr,
          "create temporary key with baseline Class and durable OperationId marker");
    if (created) RegCloseKey(created);

    HKEY temp = nullptr;
    std::wstring observed_class;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, temporary.c_str(), 0,
                      KEY_QUERY_VALUE, &temp) == ERROR_SUCCESS) {
        wchar_t buffer[256]{};
        DWORD chars = 255;
        status = RegQueryInfoKeyW(temp, buffer, &chars, nullptr, nullptr,
            nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr);
        if (status == ERROR_SUCCESS)
            observed_class.assign(buffer, chars);
        RegCloseKey(temp);
    }
    Check(observed_class == original_class,
          "temporary key must preserve the exact original Registry Class");

    HKEY opened_temporary = nullptr;
    HKEY opened_marker = nullptr;
    status = OpenValidatedOwnedTemporaryKeyForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &opened_temporary, &opened_marker);
    Check(status == ERROR_SUCCESS && opened_temporary && opened_marker,
          "validated temporary-key opener retains both exact owned handles");

    const std::wstring opened_original_path = parent + L"\\MBAPO-Txn-opened-original";
    Check(RegRenameKey(HKEY_CURRENT_USER, temporary.c_str(),
              L"MBAPO-Txn-opened-original") == ERROR_SUCCESS,
          "rename validated temporary key after the opener has retained its handle");
    HKEY opened_replacement = nullptr;
    Check(RegCreateKeyExW(HKEY_CURRENT_USER, temporary.c_str(), 0,
              const_cast<wchar_t*>(L"ForeignAfterOpenClass"),
              REG_OPTION_NON_VOLATILE, KEY_READ | KEY_WRITE, nullptr,
              &opened_replacement, nullptr) == ERROR_SUCCESS,
          "create same-name foreign replacement after validated handle acquisition");
    if (opened_replacement) RegCloseKey(opened_replacement);
    std::wstring retained_handle_class;
    if (opened_temporary) {
        wchar_t class_buffer[256]{};
        DWORD class_chars = 255;
        const LONG class_status = RegQueryInfoKeyW(opened_temporary, class_buffer,
            &class_chars, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
            nullptr, nullptr, nullptr);
        if (class_status == ERROR_SUCCESS)
            retained_handle_class.assign(class_buffer, class_chars);
    }
    Check(retained_handle_class == original_class && TestKeyExists(temporary),
          "retained handle continues to identify original key after same-name replacement");
    if (opened_marker) RegCloseKey(opened_marker);
    if (opened_temporary) RegCloseKey(opened_temporary);
    Check(RegDeleteKeyW(HKEY_CURRENT_USER, temporary.c_str()) == ERROR_SUCCESS &&
              RegRenameKey(HKEY_CURRENT_USER, opened_original_path.c_str(),
                  (L"MBAPO-Txn-" + operation).c_str()) == ERROR_SUCCESS,
          "restore original temporary path after retained-handle replacement test");

    opened_temporary = reinterpret_cast<HKEY>(static_cast<ULONG_PTR>(1));
    opened_marker = reinterpret_cast<HKEY>(static_cast<ULONG_PTR>(1));
    status = OpenValidatedOwnedTemporaryKeyForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        L"UnexpectedRegistryClass", &opened_temporary, &opened_marker);
    Check(status == ERROR_ACCESS_DENIED && !opened_temporary && !opened_marker,
          "class mismatch fails closed and returns no retained handles");

    Check(SetTestRegistryStringValue(marker, L"OperationId",
              L"{55555555-5555-5555-5555-555555555555}"),
          "replace marker OperationId for identity-mismatch test");
    status = OpenValidatedOwnedTemporaryKeyForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &opened_temporary, &opened_marker);
    Check(status == ERROR_ACCESS_DENIED && !opened_temporary && !opened_marker,
          "OperationId mismatch fails closed without returning handles");
    Check(SetTestRegistryStringValue(marker, L"OperationId", operation),
          "restore original marker OperationId after mismatch test");

    const std::wstring foreign_endpoint =
        L"{0.0.1.00000024}.{C5A8E3F4-9DA6-4021-BE77-4F0A3B2D8C69}";
    Check(SetTestRegistryStringValue(marker, L"EndpointId", foreign_endpoint),
          "replace marker EndpointId for identity-mismatch test");
    status = OpenValidatedOwnedTemporaryKeyForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &opened_temporary, &opened_marker);
    Check(status == ERROR_ACCESS_DENIED && !opened_temporary && !opened_marker,
          "EndpointId mismatch fails closed without returning handles");
    Check(SetTestRegistryStringValue(marker, L"EndpointId", endpoint),
          "restore original marker EndpointId after mismatch test");

    const std::wstring displaced_temporary = parent + L"\\MBAPO-Txn-displaced";
    Check(RegRenameKey(HKEY_CURRENT_USER, temporary.c_str(), L"MBAPO-Txn-displaced") ==
              ERROR_SUCCESS,
          "displace original temporary key before replacement-open test");
    HKEY replacement_key = nullptr;
    Check(RegCreateKeyExW(HKEY_CURRENT_USER, temporary.c_str(), 0,
              const_cast<wchar_t*>(L"ForeignReplacementClass"),
              REG_OPTION_NON_VOLATILE, KEY_READ | KEY_WRITE, nullptr,
              &replacement_key, nullptr) == ERROR_SUCCESS,
          "create foreign replacement at the former temporary path");
    if (replacement_key) RegCloseKey(replacement_key);
    status = OpenValidatedOwnedTemporaryKeyForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &opened_temporary, &opened_marker);
    Check(status == ERROR_ACCESS_DENIED && !opened_temporary && !opened_marker,
          "replacement at temporary path is rejected by retained-handle identity check");
    Check(TestKeyExists(displaced_temporary) && TestKeyExists(temporary),
          "replacement rejection preserves both original and foreign temporary keys");
    RegDeleteKeyW(HKEY_CURRENT_USER, temporary.c_str());
    Check(RegRenameKey(HKEY_CURRENT_USER, displaced_temporary.c_str(),
              (L"MBAPO-Txn-" + operation).c_str()) == ERROR_SUCCESS,
          "restore original temporary key after replacement-open test");

    HKEY published_handle = nullptr;
    status = PublishTemporaryKeyWithClassForOperation(
        HKEY_CURRENT_USER, temporary, published, marker, endpoint, operation,
        original_class, &published_handle);
    Check(status == ERROR_SUCCESS && published_handle != nullptr,
          "publish baseline-class temporary key through its validated handle");
    if (published_handle) RegCloseKey(published_handle);
    Check(TestKeyExists(published) && !TestKeyExists(temporary),
          "published key takes FxProperties name without retaining temporary name");

    HKEY existing = nullptr;
    Check(RegCreateKeyExW(HKEY_CURRENT_USER, temporary.c_str(), 0, nullptr,
        REG_OPTION_NON_VOLATILE, KEY_READ | KEY_WRITE, nullptr,
        &existing, nullptr) == ERROR_SUCCESS,
        "create second temporary key for destination-replacement rejection test");
    if (existing) RegCloseKey(existing);
    Check(PublishTemporaryKeyWithClassForOperation(
        HKEY_CURRENT_USER, temporary, published, marker, endpoint, operation,
        original_class, nullptr) != ERROR_SUCCESS,
        "publication must reject an already-existing FxProperties destination");
    Check(TestKeyExists(published),
          "failed publication must preserve the pre-existing published key");

    RegDeleteKeyW(HKEY_CURRENT_USER, temporary.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, published.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, marker.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, parent.c_str());
}

void TestAdapterCreatesBaselineTemporaryKeyWithOriginalClassAndOperationIdentity() {
    const std::wstring endpoint =
        L"{0.0.1.00000022}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    const std::wstring operation =
        L"{44444444-4444-4444-4444-444444444444}";
    const std::wstring original_class = L"WindowsOriginalFxClass";
    const std::wstring temporary_name = L"MBAPO-Txn-" + operation;
    const std::wstring temporary_path = FxParentPath(endpoint) + L"\\" + temporary_name;
    const std::wstring marker_path = OwnershipMarkerPath(endpoint);
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated endpoint parent for baseline temporary-key adapter test");

    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.relative_path.clear();
    root.exists = true;
    root.class_name = original_class;
    root.values_captured = true;
    root.security.captured = true;
    root.security.self_relative_descriptor = MakeDescriptor();
    baseline.registry_tree.fx_properties_keys.push_back(root);

    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = operation;
    intent.temporary_key_name = temporary_name;
    intent.kind = EndpointOperationKind::Detach;
    intent.stage = EndpointOperationStage::IntentPersisted;

    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    Check(adapter.CreateBaselineTemporaryKey(endpoint, baseline, intent),
          "adapter creates owned temporary root using original baseline Class");
    Check(TestKeyExists(temporary_path),
          "adapter creates temporary key and leaves final FxProperties absent");
    // Simulate process restart after the temporary/marker pair was committed
    // but before the caller persisted TemporaryKeyCreated in the Journal.
    WindowsEndpointRegistry restarted_adapter;
    Check(restarted_adapter.CreateBaselineTemporaryKey(endpoint, baseline, intent),
          "restart idempotently reopens the exact existing temporary/marker pair");
    Check(TestKeyExists(temporary_path) && TestKeyExists(marker_path),
          "restart leaves the original owned pair intact without replacement");
    Check(!TestKeyExists(FxPath(endpoint)),
          "temporary-key creation must not publish or create FxProperties");

    HKEY temporary = nullptr;
    std::wstring observed_class;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, temporary_path.c_str(), 0,
                      KEY_QUERY_VALUE, &temporary) == ERROR_SUCCESS) {
        wchar_t buffer[256]{};
        DWORD chars = 255;
        const LONG status = RegQueryInfoKeyW(temporary, buffer, &chars,
            nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
            nullptr, nullptr);
        if (status == ERROR_SUCCESS) observed_class.assign(buffer, chars);
        RegCloseKey(temporary);
    }
    Check(observed_class == original_class,
          "adapter-created temporary key retains exact original Registry Class");
    Check(TestKeyExists(marker_path),
          "adapter creates independent ownership marker for original OperationId");

    intent.stage = EndpointOperationStage::TemporaryKeyCreated;
    std::unique_ptr<IEndpointTemporaryKeyLease> lease;
    Check(adapter.OpenValidatedBaselineTemporaryKey(endpoint, baseline, intent, &lease) &&
              lease != nullptr,
          "adapter opens and retains validated temporary and marker handles in RAII lease");
    lease.reset();

    EndpointOperationIntent mismatched_operation = intent;
    mismatched_operation.operation_id = L"{55555555-5555-5555-5555-555555555555}";
    mismatched_operation.temporary_key_name = L"MBAPO-Txn-" + mismatched_operation.operation_id;
    Check(!adapter.OpenValidatedBaselineTemporaryKey(
              endpoint, baseline, mismatched_operation, &lease) && !lease,
          "adapter rejects OperationId mismatch without returning a lease");

    // A same-name temporary key without its matching marker is not adopted.
    const std::wstring orphan_endpoint =
        L"{0.0.1.00000024}.{C5A8E3F4-9DA6-4021-BE77-4FA03B2D8C69}";
    Check(CreateTestKey(FxParentPath(orphan_endpoint)),
          "create endpoint parent for orphan temporary-key rejection");
    EndpointOperationIntent orphan_intent = intent;
    orphan_intent.endpoint_id = orphan_endpoint;
    const std::wstring orphan_temp = FxParentPath(orphan_endpoint) + L"\\" +
        orphan_intent.temporary_key_name;
    Check(CreateTestKey(orphan_temp, original_class.c_str()),
          "seed same-name temporary key without a marker");
    Check(!adapter.CreateBaselineTemporaryKey(orphan_endpoint, baseline, orphan_intent),
          "refuse to adopt an existing temporary key without its matching marker");
    Check(TestKeyExists(orphan_temp) &&
              !TestKeyExists(OwnershipMarkerPath(orphan_endpoint)),
          "orphan foreign temporary key remains untouched and no marker is fabricated");

    // Existing FxProperties is a foreign target and must block temp creation.
    const std::wstring blocked_endpoint =
        L"{0.0.1.00000023}.{B4F7D2E3-8C95-4F20-AD66-3E9F2A1C7B58}";
    Check(CreateTestKey(FxParentPath(blocked_endpoint)),
          "create second isolated endpoint parent for foreign-target rejection");
    Check(CreateTestKey(FxPath(blocked_endpoint)),
          "create foreign FxProperties target that must remain untouched");
    EndpointOperationIntent blocked_intent = intent;
    blocked_intent.endpoint_id = blocked_endpoint;
    Check(!adapter.CreateBaselineTemporaryKey(blocked_endpoint, baseline, blocked_intent),
          "adapter refuses temporary creation while final FxProperties exists");
    Check(TestKeyExists(FxPath(blocked_endpoint)) &&
              !TestKeyExists(FxParentPath(blocked_endpoint) + L"\\" +
                  blocked_intent.temporary_key_name) &&
              !TestKeyExists(OwnershipMarkerPath(blocked_endpoint)),
          "foreign FxProperties and ownership namespace remain untouched");

    RegDeleteKeyW(HKEY_CURRENT_USER, temporary_path.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, marker_path.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, FxParentPath(endpoint).c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, FxPath(blocked_endpoint).c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, FxParentPath(blocked_endpoint).c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, orphan_temp.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, FxParentPath(orphan_endpoint).c_str());
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}


size_t temporary_population_failure_index = static_cast<size_t>(-1);
bool FailTemporaryPopulationAt(size_t index) {
    return index != temporary_population_failure_index;
}
void RunTemporaryPopulationRetryTest(const std::wstring& endpoint, size_t failure_index) {
    const std::wstring operation = failure_index == 0
        ? L"{66666666-6666-6666-6666-666666666660}"
        : L"{66666666-6666-6666-6666-666666666661}";
    const std::wstring temp_name = L"MBAPO-Txn-" + operation;
    const std::wstring temp_path = FxParentPath(endpoint) + L"\\" + temp_name;
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated parent for temporary population retry");
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.registry_tree.captured = true;
    const auto descriptor = MakeCurrentUserDescriptor();
    Check(!descriptor.empty(), "build caller-owned security descriptor for temporary population");
    RegistryKeyTreeSnapshot root;
    root.relative_path = L"";
    root.exists = true;
    root.class_name = L"WindowsOriginalFxClass";
    root.security.captured = true;
    root.security.self_relative_descriptor = descriptor;
    root.values_captured = true;
    NamedRegistryValue empty;
    empty.name = L"EmptyBinary";
    empty.value.kind = RegistryValueKind::Raw;
    empty.value.native_type = REG_BINARY;
    root.values.push_back(empty);
    NamedRegistryValue binary;
    binary.name = L"RawBinary";
    binary.value.kind = RegistryValueKind::Raw;
    binary.value.native_type = REG_BINARY;
    binary.value.raw_data = {0x00, 0x7f, 0x80, 0xff};
    root.values.push_back(binary);
    RegistryKeyTreeSnapshot child;
    child.relative_path = L"Nested";
    child.exists = true;
    child.class_name = L"WindowsNestedFxClass";
    child.security.captured = true;
    child.security.self_relative_descriptor = descriptor;
    child.values_captured = true;
    NamedRegistryValue multi;
    multi.name = L"MultiRaw";
    multi.value.kind = RegistryValueKind::Raw;
    multi.value.native_type = REG_MULTI_SZ;
    multi.value.raw_data = {0x61, 0, 0x62, 0, 0, 0};
    child.values.push_back(multi);
    baseline.registry_tree.fx_properties_keys = {root, child};
    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = operation;
    intent.temporary_key_name = temp_name;
    intent.kind = EndpointOperationKind::Detach;
    intent.stage = EndpointOperationStage::IntentPersisted;
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    Check(adapter.CreateBaselineTemporaryKey(endpoint, baseline, intent),
          "create owned temporary root before population");
    intent.stage = EndpointOperationStage::TemporaryKeyCreated;
    temporary_population_failure_index = failure_index;
    WindowsEndpointRegistry::SetBeforeTemporaryValueWriteHookForTesting(
        FailTemporaryPopulationAt);
    {
        std::unique_ptr<IEndpointTemporaryKeyLease> lease;
        Check(adapter.OpenValidatedBaselineTemporaryKey(endpoint, baseline, intent, &lease) &&
                  lease != nullptr, "open lease for injected partial population");
        if (lease) Check(!lease->PopulateAndValidate(baseline.registry_tree),
                         "injected first or middle value failure remains incomplete");
    }
    WindowsEndpointRegistry::SetBeforeTemporaryValueWriteHookForTesting(nullptr);
    Check(!TestKeyExists(FxPath(endpoint)),
          "failed population never creates final FxProperties");
    {
        std::unique_ptr<IEndpointTemporaryKeyLease> retry;
        Check(adapter.OpenValidatedBaselineTemporaryKey(endpoint, baseline, intent, &retry) &&
                  retry != nullptr, "reopen same owned temporary key after restart");
        if (retry) Check(retry->PopulateAndValidate(baseline.registry_tree),
                         "retry resumes matching partial values and verifies full tree");
    }
    Check(!TestKeyExists(FxPath(endpoint)),
          "population never publishes final FxProperties");
    RegDeleteTreeW(HKEY_CURRENT_USER, temp_path.c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, FxParentPath(endpoint).c_str());
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}
void TestTemporaryBaselinePopulationIsIdempotentAndFailClosed() {
    RunTemporaryPopulationRetryTest(
        L"{0.0.1.00000031}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}", 0);
    RunTemporaryPopulationRetryTest(
        L"{0.0.1.00000032}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}", 1);
}


void RunTemporaryPopulationForeignDataTest(
    const std::wstring& endpoint, bool foreign_value_conflict) {
    const std::wstring operation = foreign_value_conflict
        ? L"{66666666-6666-6666-6666-666666666662}"
        : L"{66666666-6666-6666-6666-666666666663}";
    const std::wstring temp_name = L"MBAPO-Txn-" + operation;
    const std::wstring temp_path = FxParentPath(endpoint) + L"\\" + temp_name;
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create parent for foreign-data population test");
    const auto descriptor = MakeCurrentUserDescriptor();
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.relative_path = L"";
    root.exists = true;
    root.class_name = L"WindowsOriginalFxClass";
    root.security.captured = true;
    root.security.self_relative_descriptor = descriptor;
    root.values_captured = true;
    if (foreign_value_conflict) {
        NamedRegistryValue expected;
        expected.name = L"ExistingForeignValue";
        expected.value.kind = RegistryValueKind::Raw;
        expected.value.native_type = REG_BINARY;
        expected.value.raw_data = {0x11, 0x22, 0x33};
        root.values.push_back(expected);
    }
    baseline.registry_tree.fx_properties_keys.push_back(root);
    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = operation;
    intent.temporary_key_name = temp_name;
    intent.kind = EndpointOperationKind::Detach;
    intent.stage = EndpointOperationStage::IntentPersisted;
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    Check(adapter.CreateBaselineTemporaryKey(endpoint, baseline, intent),
          "create temporary root for foreign-data test");

    if (foreign_value_conflict) {
        HKEY key = nullptr;
        LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, temp_path.c_str(), 0,
                                    KEY_SET_VALUE | KEY_QUERY_VALUE, &key);
        const BYTE foreign_bytes[] = {0xaa, 0xbb, 0xcc, 0xdd};
        if (status == ERROR_SUCCESS) {
            status = RegSetValueExW(key, L"ExistingForeignValue", 0, REG_BINARY,
                                    foreign_bytes, sizeof(foreign_bytes));
            RegCloseKey(key);
        }
        Check(status == ERROR_SUCCESS, "seed conflicting foreign value");
    } else {
        const std::wstring foreign_path = temp_path + L"\\Foreign";
        Check(CreateTestKey(foreign_path), "seed unexpected foreign subkey");
        HKEY key = nullptr;
        LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, foreign_path.c_str(), 0,
                                    KEY_SET_VALUE, &key);
        const BYTE foreign_bytes[] = {0xde, 0xad, 0xbe, 0xef};
        if (status == ERROR_SUCCESS) {
            status = RegSetValueExW(key, L"KeepMe", 0, REG_BINARY,
                                    foreign_bytes, sizeof(foreign_bytes));
            RegCloseKey(key);
        }
        Check(status == ERROR_SUCCESS, "seed foreign subkey data");
    }

    intent.stage = EndpointOperationStage::TemporaryKeyCreated;
    std::unique_ptr<IEndpointTemporaryKeyLease> lease;
    Check(adapter.OpenValidatedBaselineTemporaryKey(endpoint, baseline, intent, &lease) &&
              lease != nullptr, "open temporary lease for foreign-data test");
    if (lease) {
        Check(!lease->PopulateAndValidate(baseline.registry_tree),
              "population rejects conflicting foreign data");
    }
    if (foreign_value_conflict) {
        HKEY key = nullptr;
        LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, temp_path.c_str(), 0,
                                    KEY_QUERY_VALUE, &key);
        BYTE bytes[8]{};
        DWORD count = sizeof(bytes), type = 0;
        if (status == ERROR_SUCCESS) {
            status = RegQueryValueExW(key, L"ExistingForeignValue", nullptr,
                                      &type, bytes, &count);
            RegCloseKey(key);
        }
        Check(status == ERROR_SUCCESS && type == REG_BINARY && count == 4 &&
                  bytes[0] == 0xaa && bytes[1] == 0xbb &&
                  bytes[2] == 0xcc && bytes[3] == 0xdd,
              "conflicting foreign value remains byte-for-byte unchanged");
    } else {
        const std::wstring foreign_path = temp_path + L"\\Foreign";
        HKEY key = nullptr;
        LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, foreign_path.c_str(), 0,
                                    KEY_QUERY_VALUE, &key);
        BYTE bytes[8]{};
        DWORD count = sizeof(bytes), type = 0;
        if (status == ERROR_SUCCESS) {
            status = RegQueryValueExW(key, L"KeepMe", nullptr,
                                      &type, bytes, &count);
            RegCloseKey(key);
        }
        Check(status == ERROR_SUCCESS && type == REG_BINARY && count == 4 &&
                  bytes[0] == 0xde && bytes[1] == 0xad &&
                  bytes[2] == 0xbe && bytes[3] == 0xef,
              "unexpected foreign subkey and its raw value remain unchanged");
    }
    Check(!TestKeyExists(FxPath(endpoint)),
          "foreign-data rejection never publishes final FxProperties");
    lease.reset();
    RegDeleteTreeW(HKEY_CURRENT_USER, temp_path.c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, FxParentPath(endpoint).c_str());
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}
void TestTemporaryPopulationPreservesForeignData() {
    RunTemporaryPopulationForeignDataTest(
        L"{0.0.1.00000033}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}", true);
    RunTemporaryPopulationForeignDataTest(
        L"{0.0.1.00000034}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}", false);
}

void RunLeasePublicationTest(const std::wstring& endpoint, bool foreign_target) {
    const std::wstring operation = foreign_target
        ? L"{66666666-6666-6666-6666-666666666665}"
        : L"{66666666-6666-6666-6666-666666666666}";
    const std::wstring temp_name = L"MBAPO-Txn-" + operation;
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated parent for lease publication");
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.relative_path = L"";
    root.exists = true;
    root.class_name = L"WindowsOriginalFxClass";
    root.security.captured = true;
    root.security.self_relative_descriptor = MakeCurrentUserDescriptor();
    root.values_captured = true;
    NamedRegistryValue expected;
    expected.name = L"PublishedRaw";
    expected.value.kind = RegistryValueKind::Raw;
    expected.value.native_type = REG_BINARY;
    expected.value.raw_data = {0x00, 0x42, 0x00, 0xff};
    root.values.push_back(expected);
    baseline.registry_tree.fx_properties_keys.push_back(root);

    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = operation;
    intent.temporary_key_name = temp_name;
    intent.kind = EndpointOperationKind::Detach;
    intent.stage = EndpointOperationStage::IntentPersisted;
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    Check(adapter.CreateBaselineTemporaryKey(endpoint, baseline, intent),
          "create owned temporary key before publication");
    intent.stage = EndpointOperationStage::TemporaryKeyCreated;
    std::unique_ptr<IEndpointTemporaryKeyLease> lease;
    Check(adapter.OpenValidatedBaselineTemporaryKey(endpoint, baseline, intent, &lease) &&
              lease != nullptr, "open retained temporary and marker handles");
    if (lease) {
        Check(!lease->PublishToBaselineKey(),
              "reject publication before population validation");
        Check(lease->PopulateAndValidate(baseline.registry_tree),
              "populate and validate temporary key before publication");
        if (foreign_target) {
            Check(CreateTestKey(FxPath(endpoint), L"ForeignOriginalClass"),
                  "create external final key after lease validation");
            HKEY external = nullptr;
            LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, FxPath(endpoint).c_str(), 0,
                                        KEY_SET_VALUE, &external);
            const BYTE foreign_bytes[] = {0xde, 0xad, 0xbe, 0xef};
            if (status == ERROR_SUCCESS) {
                status = RegSetValueExW(external, L"ForeignKeep", 0, REG_BINARY,
                                        foreign_bytes, sizeof(foreign_bytes));
                RegCloseKey(external);
            }
            Check(status == ERROR_SUCCESS, "seed external destination data");
            Check(!lease->PublishToBaselineKey(),
                  "refuse publication when external FxProperties appeared");
            HKEY verify = nullptr;
            status = RegOpenKeyExW(HKEY_CURRENT_USER, FxPath(endpoint).c_str(), 0,
                                   KEY_QUERY_VALUE, &verify);
            BYTE observed[4]{};
            DWORD bytes = sizeof(observed), type = 0;
            if (status == ERROR_SUCCESS) {
                status = RegQueryValueExW(verify, L"ForeignKeep", nullptr,
                                          &type, observed, &bytes);
                RegCloseKey(verify);
            }
            Check(status == ERROR_SUCCESS && type == REG_BINARY && bytes == 4 &&
                      observed[0] == 0xde && observed[1] == 0xad &&
                      observed[2] == 0xbe && observed[3] == 0xef,
                  "external destination and raw bytes remain unchanged");
        } else {
            Check(lease->PublishToBaselineKey(),
                  "publish validated temporary key through retained handle");
            Check(lease->PublishToBaselineKey(),
                  "repeat publication idempotently on same lease");
            Check(TestKeyExists(FxPath(endpoint)),
                  "published key is visible at FxProperties");
            lease.reset();
            // Simulate restart after atomic rename but before the Journal CAS.
            WindowsEndpointRegistry restarted_adapter;
            intent.stage = EndpointOperationStage::TemporaryKeyValidated;
            std::unique_ptr<IEndpointTemporaryKeyLease> restarted_lease;
            Check(restarted_adapter.OpenValidatedBaselineTemporaryKey(
                      endpoint, baseline, intent, &restarted_lease) &&
                      restarted_lease != nullptr,
                  "restart reopens the published baseline key using its retained marker identity");
            if (restarted_lease) {
                Check(restarted_lease->PopulateAndValidate(baseline.registry_tree),
                      "restart validates published tree read-only without repopulating");
                Check(restarted_lease->PublishToBaselineKey(),
                      "restart treats already-published key as idempotently published");
            }
            restarted_lease.reset();
            intent.stage = EndpointOperationStage::TemporaryKeyPublished;
            std::unique_ptr<IEndpointTemporaryKeyLease> published_lease;
            Check(restarted_adapter.OpenValidatedBaselineTemporaryKey(
                      endpoint, baseline, intent, &published_lease) &&
                      published_lease != nullptr,
                  "reopen published baseline at TemporaryKeyPublished");
            if (published_lease)
                Check(published_lease->PopulateAndValidate(baseline.registry_tree),
                      "verify exact published baseline tree read-only");
            published_lease.reset();
            intent.stage = EndpointOperationStage::BaselineKeyRestored;
            std::unique_ptr<IEndpointTemporaryKeyLease> restored_lease;
            Check(restarted_adapter.OpenValidatedBaselineTemporaryKey(
                      endpoint, baseline, intent, &restored_lease) &&
                      restored_lease != nullptr,
                  "reopen verified baseline at BaselineKeyRestored");
            if (restored_lease)
                Check(restored_lease->PopulateAndValidate(baseline.registry_tree),
                      "revalidate exact baseline before Journal completion");
            HKEY verify = nullptr;
            LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, FxPath(endpoint).c_str(), 0,
                                        KEY_QUERY_VALUE, &verify);
            BYTE observed[4]{};
            DWORD bytes = sizeof(observed), type = 0;
            if (status == ERROR_SUCCESS) {
                status = RegQueryValueExW(verify, L"PublishedRaw", nullptr,
                                          &type, observed, &bytes);
                RegCloseKey(verify);
            }
            Check(status == ERROR_SUCCESS && type == REG_BINARY && bytes == 4 &&
                      observed[0] == 0x00 && observed[1] == 0x42 &&
                      observed[2] == 0x00 && observed[3] == 0xff,
                  "published baseline raw bytes and native type are exact");
        }
    }
    lease.reset();
    RegDeleteTreeW(HKEY_CURRENT_USER, FxPath(endpoint).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER,
                   (FxParentPath(endpoint) + L"\\" + temp_name).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, FxParentPath(endpoint).c_str());
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}
void TestLeasePublicationIsHandleBasedAndNeverReplacesExternalTarget() {
    RunLeasePublicationTest(
        L"{0.0.1.00000035}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}", false);
    RunLeasePublicationTest(
        L"{0.0.1.00000036}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}", true);
}

void TestAdapterOwnedFxKeyLifecycleUsesTransactionalOwnership() {
    const std::wstring endpoint =
        L"{0.0.1.00000002}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)), "create isolated HKCU endpoint parent");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue desired;
    desired.kind = RegistryValueKind::String;
    desired.native_type = REG_SZ;
    desired.string_value = L"owned-value";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", desired),
          "WriteValue creates owned FxProperties and verifies the value");
    Check(TestKeyExists(FxPath(endpoint)) && TestKeyExists(OwnershipMarkerPath(endpoint)),
          "owned FxProperties and independent marker both exist");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "delete integration value before owned-key cleanup");
    Check(adapter.RemoveFxKeyIfEmpty(endpoint),
          "RemoveFxKeyIfEmpty deletes an empty key with matching ownership");
    Check(!TestKeyExists(FxPath(endpoint)) && !TestKeyExists(OwnershipMarkerPath(endpoint)),
          "owned target and marker are removed together");
    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}
void TestWriteValueKeepsUsingOriginalHandleAfterSameNameReplacement() {
    const std::wstring endpoint =
        L"{0.0.1.00000005}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated HKCU parent for WriteValue handle replacement test");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;

    RegistryValue desired;
    desired.kind = RegistryValueKind::String;
    desired.native_type = REG_SZ;
    desired.string_value = L"must-follow-original-handle";

    rename_owned_target_status = ERROR_GEN_FAILURE;
    create_replacement_target_status = ERROR_GEN_FAILURE;
    renamed_owned_target_path.clear();
    WindowsEndpointRegistry::SetBeforeOwnedFxValueWriteHookForTesting(
        RenameOwnedTargetAndCreateReplacement);
    const bool write_succeeded =
        adapter.WriteValue(endpoint, L"HandleIdentityProof", desired);
    WindowsEndpointRegistry::SetBeforeOwnedFxValueWriteHookForTesting(nullptr);

    Check(rename_owned_target_status == ERROR_SUCCESS,
          "rename original FxProperties while WriteValue retains its handle");
    Check(create_replacement_target_status == ERROR_SUCCESS,
          "create a same-name replacement after original key is renamed");
    Check(write_succeeded,
          "WriteValue must complete through the original opened registry handle");

    std::wstring original_value;
    Check(ReadRegistryStringForTest(
              renamed_owned_target_path, L"HandleIdentityProof", &original_value) &&
              original_value == desired.string_value,
          "write must land in the original key now reachable only by its renamed path");

    std::optional<RegistryValue> replacement_value;
    Check(adapter.ReadValue(endpoint, L"HandleIdentityProof", &replacement_value) &&
              !replacement_value,
          "same-name replacement key must remain untouched");

    RegDeleteKeyW(HKEY_CURRENT_USER, renamed_owned_target_path.c_str());
    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestRestoreKeySecurityUsesOriginalHandleAfterSameNameReplacement() {
    const std::wstring endpoint =
        L"{0.0.1.00000006}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    const std::wstring parent_path = FxParentPath(endpoint);
    const std::wstring target_path = FxPath(endpoint);
    Check(CreateTestKey(parent_path),
          "create isolated HKCU parent for security restore replacement test");
    Check(CreateTestKey(target_path),
          "create original FxProperties key for security restore replacement test");

    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryKeySecuritySnapshot baseline;
    Check(adapter.CaptureKeySecurity(endpoint, true, &baseline) &&
              baseline.captured && !baseline.self_relative_descriptor.empty(),
          "capture immutable original FxProperties security descriptor");

    security_replacement_rename_status = ERROR_GEN_FAILURE;
    security_replacement_create_status = ERROR_GEN_FAILURE;
    renamed_security_target_path.clear();
    replacement_security_before.clear();
    WindowsEndpointRegistry::SetAfterRestoreSecurityHandleOpenHookForTesting(
        ReplaceSecurityTargetAfterHandleOpen);
    const bool restored = adapter.RestoreKeySecurity(endpoint, true, baseline);
    WindowsEndpointRegistry::SetAfterRestoreSecurityHandleOpenHookForTesting(nullptr);

    Check(security_replacement_rename_status == ERROR_SUCCESS,
          "rename original FxProperties after restore opens its security handle");
    Check(security_replacement_create_status == ERROR_SUCCESS,
          "create same-name replacement while original security handle remains open");
    Check(restored,
          "restore original descriptor through the already-opened original handle");

    HKEY original = nullptr;
    std::vector<std::uint8_t> original_after;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, renamed_security_target_path.c_str(),
                        0, READ_CONTROL, &original) == ERROR_SUCCESS,
          "open renamed original FxProperties after restore");
    if (original) {
        Check(CaptureRegistrySecurityForTest(original, &original_after),
              "capture restored descriptor from renamed original key");
        RegCloseKey(original);
    }
    Check(original_after == baseline.self_relative_descriptor,
          "original key receives its immutable baseline Owner and DACL");

    HKEY replacement = nullptr;
    std::vector<std::uint8_t> replacement_after;
    Check(RegOpenKeyExW(HKEY_CURRENT_USER, target_path.c_str(), 0,
                        READ_CONTROL, &replacement) == ERROR_SUCCESS,
          "open same-name replacement after restore");
    if (replacement) {
        Check(CaptureRegistrySecurityForTest(replacement, &replacement_after),
              "capture same-name replacement security descriptor after restore");
        RegCloseKey(replacement);
    }
    Check(!replacement_security_before.empty() &&
              replacement_after == replacement_security_before,
          "same-name replacement Owner and DACL remain unchanged");

    RegDeleteKeyW(HKEY_CURRENT_USER, renamed_security_target_path.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, target_path.c_str());
    RegDeleteKeyW(HKEY_CURRENT_USER, parent_path.c_str());
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestAdapterPreservesReplacementFxKeyWithoutOwnershipClass() {
    const std::wstring endpoint =
        L"{0.0.1.00000003}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    Check(CreateTestKey(FxParentPath(endpoint)), "create isolated HKCU replacement parent");
    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    RegistryValue desired;
    desired.kind = RegistryValueKind::String;
    desired.native_type = REG_SZ;
    desired.string_value = L"temporary";
    Check(adapter.WriteValue(endpoint, L"IntegrationValue", desired),
          "create initial owned key before replacement simulation");
    Check(adapter.DeleteValue(endpoint, L"IntegrationValue"),
          "empty initial key before replacement simulation");
    Check(RegDeleteKeyW(HKEY_CURRENT_USER, FxPath(endpoint).c_str()) == ERROR_SUCCESS,
          "delete original owned key while retaining marker");
    Check(CreateTestKey(FxPath(endpoint)), "create replacement key without ownership Class");
    Check(!adapter.RemoveFxKeyIfEmpty(endpoint),
          "refuse to delete replacement key without matching Class");
    Check(TestKeyExists(FxPath(endpoint)) && TestKeyExists(OwnershipMarkerPath(endpoint)),
          "preserve replacement key and marker after ownership mismatch");
    CleanupTestOwnership(endpoint);
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

void TestFxOverrideFailuresKeepJournalPendingUntilRecovery() {
    state = {};
    state.expected_fx_descriptor = MakeDescriptor();
    Check(!state.expected_fx_descriptor.empty(),
          "create valid immutable FxProperties security descriptor");
    // First factory call fails while creating the Fx override. The immediate
    // rollback reopen fails too. A later recovery retry receives a valid handle.
    state.fx_factory_results = {0, 0, 1};

    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.fx_values_captured = true;
    baseline.device_key_security.captured = true;
    baseline.device_key_security.self_relative_descriptor =
        state.expected_fx_descriptor;
    baseline.fx_key_security.captured = true;
    baseline.fx_key_security.self_relative_descriptor =
        state.expected_fx_descriptor;

    const std::wstring endpoint =
        L"{0.0.1.00000001}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";

    WindowsEndpointRegistry::SetOverrideFactoryForTesting(&CreateFakeOverride);
    WindowsEndpointRegistry::SetFxKeyExistsForTesting(&FakeFxKeyExists);
    {
        WindowsEndpointRegistry adapter;
        AdapterBackedRegistry registry(adapter, baseline);
        FakeBaselineStore baselines(baseline);
        FakeValidator validator;
        FakeJournal journal;
        EndpointBindingManager manager(registry, baselines, validator, &journal);

        Check(manager.Attach(endpoint) == BindingResult::RegistryFailure,
              "Attach must fail when Fx override creation and rollback reopen fail");
        Check(state.fx_factory_index == 2,
              "Attach and its immediate rollback must both attempt Fx override creation");
        Check(registry.AttachSecurityRestorePending(),
              "failed rollback must retain mandatory adapter restoration state");
        Check(journal.pending && journal.begin_calls == 1 &&
                  journal.complete_calls == 0,
              "Journal must remain pending after native Fx restore failure");

        Check(manager.Detach(endpoint) == BindingResult::Success,
              "Detach recovery must retry Fx override restoration and verify the endpoint");
        Check(!registry.AttachSecurityRestorePending(),
              "successful manager recovery must clear adapter restore state");
        Check(state.fx_factory_index == 3 && state.fx_restore_calls == 1 &&
                  state.received_fx_descriptor == state.expected_fx_descriptor,
              "Detach recovery must apply the original Fx descriptor exactly once");
        Check(!journal.pending && journal.begin_calls == 1 &&
                  journal.complete_calls == 1,
              "Journal may complete only after manager recovery verification");
        Check(state.parent_factory_calls == 1 && state.parent_restore_calls == 1,
              "parent override must remain retained and be restored before FxProperties");
    }
    WindowsEndpointRegistry::SetOverrideFactoryForTesting(nullptr);
    WindowsEndpointRegistry::SetFxKeyExistsForTesting(nullptr);
}
}

void TestMinimalBaselineRestoreImagePopulatesOnlyManagedValues() {
    const std::wstring endpoint =
        L"{0.0.1.00000071}.{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}";
    const std::wstring operation =
        L"{77777777-7777-4777-8777-777777777777}";
    const std::wstring temporary_name = L"MBAPO-Txn-" + operation;
    const std::wstring temporary_path =
        FxParentPath(endpoint) + L"\\" + temporary_name;
    Check(CreateTestKey(FxParentPath(endpoint)),
          "create isolated parent for minimal baseline restore image");

    const auto descriptor = MakeCurrentUserDescriptor();
    EndpointBaseline baseline;
    baseline.fx_key_existed = true;
    baseline.registry_tree.captured = true;
    RegistryKeyTreeSnapshot root;
    root.relative_path.clear();
    root.exists = true;
    root.class_name = L"MinimalOriginalFxClass";
    root.values_captured = true;
    root.security.captured = true;
    root.security.self_relative_descriptor = descriptor;
    baseline.registry_tree.fx_properties_keys.push_back(root);

    EndpointBaselineRestoreImage image;
    image.fx_key_existed = true;
    image.fx_key_class = root.class_name;
    image.fx_key_security.captured = true;
    image.fx_key_security.self_relative_descriptor = descriptor;
    RegistryValue association;
    association.kind = RegistryValueKind::Raw;
    association.native_type = REG_BINARY;
    association.raw_data = {0x10, 0x20, 0x30};
    image.association = association;
    RegistryValue composite;
    composite.kind = RegistryValueKind::Raw;
    composite.native_type = REG_BINARY;
    composite.raw_data = {0x40, 0x50, 0x60, 0x70};
    image.composite_fx = composite;

    EndpointOperationIntent intent;
    intent.endpoint_id = endpoint;
    intent.operation_id = operation;
    intent.temporary_key_name = temporary_name;
    intent.kind = EndpointOperationKind::Detach;
    intent.stage = EndpointOperationStage::IntentPersisted;

    WindowsEndpointRegistry::SetRegistryRootForTesting(HKEY_CURRENT_USER);
    WindowsEndpointRegistry adapter;
    Check(adapter.CreateBaselineTemporaryKey(endpoint, baseline, intent),
          "create owned temporary key for minimal restore image");
    intent.stage = EndpointOperationStage::TemporaryKeyCreated;
    std::unique_ptr<IEndpointTemporaryKeyLease> lease;
    Check(adapter.OpenValidatedBaselineTemporaryKey(
              endpoint, baseline, intent, &lease) && lease,
          "open validated lease for minimal restore image");
    if (lease) {
        Check(lease->PopulateAndValidate(image),
              "populate and validate only the two managed root values");
        Check(lease->PublishToBaselineKey(),
              "publish fully validated minimal restore image");
    }
    lease.reset();

    auto verify_value = [&](const wchar_t* name,
                            const std::vector<std::uint8_t>& expected) {
        HKEY key = nullptr;
        LONG status = RegOpenKeyExW(
            HKEY_CURRENT_USER, FxPath(endpoint).c_str(), 0, KEY_QUERY_VALUE, &key);
        DWORD type = 0, bytes = 0;
        if (status == ERROR_SUCCESS)
            status = RegQueryValueExW(key, name, nullptr, &type, nullptr, &bytes);
        std::vector<std::uint8_t> actual(bytes);
        if (status == ERROR_SUCCESS)
            status = RegQueryValueExW(key, name, nullptr, &type,
                actual.empty() ? nullptr : actual.data(), &bytes);
        if (key) RegCloseKey(key);
        return status == ERROR_SUCCESS && type == REG_BINARY &&
            bytes == expected.size() && actual == expected;
    };
    Check(verify_value(kFxAssociationValue, association.raw_data),
          "minimal reconstruction preserves Association native type and raw bytes");
    Check(verify_value(kCompositeFxValue, composite.raw_data),
          "minimal reconstruction preserves CompositeFX native type and raw bytes");

    HKEY published = nullptr;
    LONG status = RegOpenKeyExW(
        HKEY_CURRENT_USER, FxPath(endpoint).c_str(), 0,
        KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, &published);
    DWORD values = 0, subkeys = 0;
    if (status == ERROR_SUCCESS) {
        status = RegQueryInfoKeyW(published, nullptr, nullptr, nullptr,
            &subkeys, nullptr, nullptr, &values, nullptr, nullptr, nullptr, nullptr);
        RegCloseKey(published);
    }
    Check(status == ERROR_SUCCESS && values == 2 && subkeys == 0,
          "minimal reconstruction creates no historical vendor values or descendants");

    RegDeleteTreeW(HKEY_CURRENT_USER, FxPath(endpoint).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, temporary_path.c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, OwnershipMarkerPath(endpoint).c_str());
    RegDeleteTreeW(HKEY_CURRENT_USER, FxParentPath(endpoint).c_str());
    WindowsEndpointRegistry::SetRegistryRootForTesting(nullptr);
}

int main() {
    TestDetachRecoveryKeepsReplacementFxKeyAndJournalPending();
    TestDetachRecoveryKeepsReplacementFxKeyWithDifferentClass();
    TestDetachRecoveryKeepsOwnedKeyWhenMarkerOperationIdIsTampered();
    TestDetachRecoveryKeepsOwnedKeyWhenMarkerOperationIdIsMalformed();
    TestDetachRecoveryKeepsOwnedKeyWhenMarkerEndpointIdIsTampered();
    TestDetachRecoveryKeepsOwnedKeyWhenMarkerSchemaIsUnsupported();
    TestDetachRecoveryKeepsOwnedKeyWhenMarkerSchemaTypeIsInvalid();
    TestDetachRecoveryKeepsOwnedKeyWhenMarkerHasUnexpectedValue();
    TestDetachRecoveryKeepsOwnedKeyWhenOwnershipMarkerHasUnexpectedSubkey();
    TestDetachRecoveryKeepsOwnedKeyWhenOwnerMarkerOwnerNameIsTampered();
    TestDetachRecoveryKeepsOwnedKeyWhenOwnerMarkerTypeIsInvalid();
    TestDetachRecoveryKeepsOwnedKeyWhenOwnerMarkerFieldIsMissing();
    TestDetachRecoveryKeepsOwnedKeyWhenOperationMarkerFieldIsMissing();
    TestDetachRecoveryKeepsOwnedKeyWhenEndpointMarkerFieldIsMissing();
    TestDetachRecoveryKeepsTargetWhenOwnershipMarkerIsMissing();
    TestBaselineClassTemporaryKeyPublicationPreservesClassAndRejectsReplacement();
    TestMinimalBaselineRestoreImagePopulatesOnlyManagedValues();
    TestAdapterCreatesBaselineTemporaryKeyWithOriginalClassAndOperationIdentity();
    TestTemporaryBaselinePopulationIsIdempotentAndFailClosed();
    TestTemporaryPopulationPreservesForeignData();
    TestLeasePublicationIsHandleBasedAndNeverReplacesExternalTarget();
    TestAdapterOwnedFxKeyLifecycleUsesTransactionalOwnership();
    TestWriteValueKeepsUsingOriginalHandleAfterSameNameReplacement();
    TestRestoreKeySecurityUsesOriginalHandleAfterSameNameReplacement();
    TestAdapterPreservesReplacementFxKeyWithoutOwnershipClass();
    TestFxOverrideFailuresKeepJournalPendingUntilRecovery();
    std::printf("windows_endpoint_registry_tests: %s (%d failures)\n",
        failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
