#include "platform/windows/registry_ownership_transaction.h"

#include <ktmw32.h>
#include <objbase.h>
#include <cwchar>
#include <cstdio>
#include <limits>

namespace micbridge::platform::windows {
namespace {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
BeforeCommittedTargetOpenHookForTesting g_before_committed_target_open_hook = nullptr;
BeforeOwnedTemporaryRenameHookForTesting g_before_owned_temporary_rename_hook = nullptr;
BeforeBaselineMarkerRemovalHookForTesting g_before_baseline_marker_removal_hook = nullptr;
#endif
constexpr wchar_t kOwnerValue[] = L"Owner";
constexpr wchar_t kEndpointValue[] = L"EndpointId";
constexpr wchar_t kOperationValue[] = L"OperationId";
constexpr wchar_t kSchemaValue[] = L"SchemaVersion";
constexpr wchar_t kOwnerName[] = L"MicBridgeAPO";
constexpr DWORD kSchemaVersion = 1;

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
void LogCreateStage(const char* stage, LONG status,
                    bool handle_requested, bool target_open) {
    std::fprintf(stderr,
        "[RegistryOwnership.Create] stage=%s win32=%ld handle_requested=%u target_open=%u\n",
        stage, static_cast<long>(status),
        handle_requested ? 1u : 0u, target_open ? 1u : 0u);
    std::fflush(stderr);
}
#endif

LONG WriteString(HKEY key, const wchar_t* name, const std::wstring& value) {
    if (value.size() >= (MAXDWORD / sizeof(wchar_t))) return ERROR_INVALID_DATA;
    const DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
    return RegSetValueExW(key, name, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(value.c_str()), bytes);
}

LONG WriteDword(HKEY key, const wchar_t* name, DWORD value) {
    return RegSetValueExW(key, name, 0, REG_DWORD,
        reinterpret_cast<const BYTE*>(&value), sizeof(value));
}

LONG ValidateOwnershipMarker(
    HKEY marker, const std::wstring& endpoint_id, std::wstring* operation_id);

LONG ReadKeyClass(HKEY key, std::wstring* key_class) {
    if (!key || !key_class) return ERROR_INVALID_PARAMETER;
    wchar_t buffer[64]{};
    DWORD chars = static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0]));
    const LONG status = RegQueryInfoKeyW(
        key, buffer, &chars, nullptr, nullptr, nullptr, nullptr,
        nullptr, nullptr, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS) return status;
    if (chars >= sizeof(buffer) / sizeof(buffer[0]))
        return ERROR_INVALID_DATA;
    if (chars == 0) {
        key_class->clear();
        return ERROR_SUCCESS;
    }
    *key_class = std::wstring(buffer, chars);
    if (key_class->find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_DATA;
    return ERROR_SUCCESS;
}
}

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
void SetBeforeCommittedTargetOpenHookForTesting(
    BeforeCommittedTargetOpenHookForTesting hook) noexcept {
    g_before_committed_target_open_hook = hook;
}
void SetBeforeOwnedTemporaryRenameHookForTesting(
    BeforeOwnedTemporaryRenameHookForTesting hook) noexcept {
    g_before_owned_temporary_rename_hook = hook;
}
void SetBeforeBaselineMarkerRemovalHookForTesting(
    BeforeBaselineMarkerRemovalHookForTesting hook) noexcept {
    g_before_baseline_marker_removal_hook = hook;
}
#endif

LONG CreateRegistryKeyWithOwnershipMarker(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    std::wstring* operation_id,
    HKEY* created_target_handle) {
    if (!operation_id) {
        if (created_target_handle) *created_target_handle = nullptr;
        return ERROR_INVALID_PARAMETER;
    }
    operation_id->clear();
    GUID operation{};
    const HRESULT guid_status = CoCreateGuid(&operation);
    if (FAILED(guid_status)) return HRESULT_CODE(guid_status);
    wchar_t operation_text[40]{};
    if (!StringFromGUID2(operation, operation_text, 40))
        return ERROR_INVALID_DATA;
    const std::wstring generated_operation(operation_text);
    const LONG status = CreateRegistryKeyWithOwnershipMarkerForOperation(
        hive, target_key_path, marker_key_path, endpoint_id,
        generated_operation, created_target_handle);
    if (status == ERROR_SUCCESS) *operation_id = generated_operation;
    return status;
}

LONG CreateRegistryKeyWithOwnershipMarkerForOperation(
    HKEY hive, const std::wstring& target_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    const std::wstring& operation_text, HKEY* created_target_handle) {
    return CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
        hive, target_key_path, marker_key_path, endpoint_id,
        operation_text, operation_text, created_target_handle);
}

LONG CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    const std::wstring& operation_text,
    const std::wstring& target_class_text,
    HKEY* created_target_handle) {
    if (created_target_handle) *created_target_handle = nullptr;
    if (!hive || target_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || target_key_path == marker_key_path)
        return ERROR_INVALID_PARAMETER;
    if (operation_text.size() != 38 || target_class_text.size() > 255 ||
        target_class_text.find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_DATA;

    GUID operation{};
    if (FAILED(CLSIDFromString(operation_text.c_str(), &operation)))
        return ERROR_INVALID_DATA;
    wchar_t canonical_operation[40]{};
    if (!StringFromGUID2(operation, canonical_operation, 40) ||
        operation_text != canonical_operation)
        return ERROR_INVALID_DATA;

    wchar_t transaction_description[] = L"MicBridgeAPO endpoint ownership";
    HANDLE transaction = CreateTransaction(
        nullptr, nullptr, 0, 0, 0, 0, transaction_description);
    if (transaction == INVALID_HANDLE_VALUE) {
        const LONG create_transaction_status = GetLastError();
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("CreateTransaction", create_transaction_status,
                       created_target_handle != nullptr, false);
#endif
        return create_transaction_status;
    }

    HKEY target = nullptr;
    HKEY marker = nullptr;
    DWORD target_disposition = 0;
    DWORD marker_disposition = 0;
    std::wstring target_class = target_class_text;
    LONG status = RegCreateKeyTransactedW(
        hive, target_key_path.c_str(), 0, target_class.data(), REG_OPTION_NON_VOLATILE,
        KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_CREATE_SUB_KEY | DELETE,
        nullptr, &target, &target_disposition, transaction, nullptr);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    LogCreateStage("RegCreateTarget", status,
                   created_target_handle != nullptr, target != nullptr);
#endif

    if (status == ERROR_SUCCESS &&
        target_disposition != REG_CREATED_NEW_KEY)
        status = ERROR_ALREADY_EXISTS;

    if (status == ERROR_SUCCESS) {
        status = RegCreateKeyTransactedW(
            hive, marker_key_path.c_str(), 0, nullptr, REG_OPTION_NON_VOLATILE,
            KEY_QUERY_VALUE | KEY_SET_VALUE | DELETE,
            nullptr, &marker, &marker_disposition, transaction, nullptr);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("RegCreateMarker", status,
                       created_target_handle != nullptr, target != nullptr);
#endif
        if (status == ERROR_SUCCESS &&
            marker_disposition != REG_CREATED_NEW_KEY)
            status = ERROR_ALREADY_EXISTS;
    }

    if (status == ERROR_SUCCESS) {
        std::wstring observed_class;
        status = ReadKeyClass(target, &observed_class);
        if (status == ERROR_SUCCESS && observed_class != target_class_text)
            status = ERROR_INVALID_DATA;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("ReadAndVerifyTargetClass", status,
                       created_target_handle != nullptr, target != nullptr);
#endif
    }

    if (status == ERROR_SUCCESS) {
        status = WriteString(marker, kOwnerValue, kOwnerName);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("WriteMarkerOwner", status,
                       created_target_handle != nullptr, target != nullptr);
#endif
    }
    if (status == ERROR_SUCCESS) {
        status = WriteString(marker, kEndpointValue, endpoint_id);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("WriteMarkerEndpointId", status,
                       created_target_handle != nullptr, target != nullptr);
#endif
    }
    if (status == ERROR_SUCCESS) {
        status = WriteString(marker, kOperationValue, operation_text);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("WriteMarkerOperationId", status,
                       created_target_handle != nullptr, target != nullptr);
#endif
    }
    if (status == ERROR_SUCCESS) {
        status = WriteDword(marker, kSchemaValue, kSchemaVersion);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("WriteMarkerSchemaVersion", status,
                       created_target_handle != nullptr, target != nullptr);
#endif
    }

    // The target handle is retained only when the caller explicitly asks
    // for it. Legacy callers keep the original close-before-commit lifecycle.
    // Callers requesting the handle receive this exact transaction handle,
    // avoiding a path reopen that could select a same-name replacement.
    if (marker) RegCloseKey(marker);
    if (!created_target_handle && target) {
        RegCloseKey(target);
        target = nullptr;
    }

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    LogCreateStage("BeforeCommit", status,
                   created_target_handle != nullptr, target != nullptr);
#endif
    if (status == ERROR_SUCCESS) {
        if (!CommitTransaction(transaction)) {
            status = GetLastError();
            if (status == ERROR_SUCCESS) status = ERROR_GEN_FAILURE;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            LogCreateStage("CommitTransaction", status,
                           created_target_handle != nullptr, target != nullptr);
#endif
        } else {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            LogCreateStage("CommitTransaction", ERROR_SUCCESS,
                           created_target_handle != nullptr, target != nullptr);
#endif
        }
    }
    if (status != ERROR_SUCCESS)
        RollbackTransaction(transaction);
    CloseHandle(transaction);

    if (status == ERROR_SUCCESS && created_target_handle) {
        // KTM handles become unusable for registry operations after commit
        // (ERROR_TRANSACTION_NOT_ACTIVE). Close the transaction-bound handle,
        // then open the committed target once and validate its identity through
        // that same stable handle before returning it to the caller.
        if (target) {
            RegCloseKey(target);
            target = nullptr;
        }

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        if (g_before_committed_target_open_hook)
            g_before_committed_target_open_hook(hive, target_key_path);
#endif
        HKEY committed_target = nullptr;
        HKEY committed_marker = nullptr;
        status = RegOpenKeyExW(
            hive, target_key_path.c_str(), 0,
            KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_CREATE_SUB_KEY | DELETE,
            &committed_target);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("ReopenCommittedTarget", status,
                       true, committed_target != nullptr);
#endif
        if (status == ERROR_SUCCESS) {
            status = RegOpenKeyExW(
                hive, marker_key_path.c_str(), 0,
                KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS,
                &committed_marker);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            LogCreateStage("ReopenCommittedMarker", status,
                           true, committed_target != nullptr);
#endif
        }

        std::wstring verified_operation;
        if (status == ERROR_SUCCESS)
            status = ValidateOwnershipMarker(
                committed_marker, endpoint_id, &verified_operation);
        if (status == ERROR_SUCCESS && verified_operation != operation_text)
            status = ERROR_ACCESS_DENIED;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        LogCreateStage("VerifyCommittedMarker", status,
                       true, committed_target != nullptr);
#endif

        if (status == ERROR_SUCCESS) {
            std::wstring committed_class;
            status = ReadKeyClass(committed_target, &committed_class);
            if (status == ERROR_SUCCESS && committed_class != target_class_text)
                status = ERROR_ACCESS_DENIED;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            LogCreateStage("VerifyCommittedTargetClass", status,
                           true, committed_target != nullptr);
#endif
        }

        if (committed_marker) RegCloseKey(committed_marker);
        if (status == ERROR_SUCCESS) {
            *created_target_handle = committed_target;
            committed_target = nullptr;
        }
        if (committed_target) RegCloseKey(committed_target);
    }

    if (target) RegCloseKey(target);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    LogCreateStage("Return", status,
                   created_target_handle != nullptr,
                   created_target_handle && *created_target_handle != nullptr);
#endif
    return status;
}

namespace {
LONG ReadMarkerString(HKEY key, const wchar_t* name, std::wstring* value) {
    if (!value) return ERROR_INVALID_PARAMETER;
    DWORD type = 0;
    DWORD bytes = 0;
    LONG status = RegQueryValueExW(key, name, nullptr, &type, nullptr, &bytes);
    if (status != ERROR_SUCCESS) return status;
    if (type != REG_SZ || bytes < sizeof(wchar_t) ||
        bytes > 4096 * sizeof(wchar_t) || bytes % sizeof(wchar_t) != 0)
        return ERROR_INVALID_DATA;
    std::wstring buffer(bytes / sizeof(wchar_t), L'\0');
    status = RegQueryValueExW(key, name, nullptr, &type,
        reinterpret_cast<BYTE*>(buffer.data()), &bytes);
    if (status != ERROR_SUCCESS) return status;
    if (type != REG_SZ || buffer.empty() || buffer.back() != L'\0')
        return ERROR_INVALID_DATA;
    buffer.pop_back();
    if (buffer.find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_DATA;
    *value = std::move(buffer);
    return ERROR_SUCCESS;
}

LONG ValidateOwnershipMarker(
    HKEY marker, const std::wstring& endpoint_id, std::wstring* operation_id) {
    if (!operation_id) return ERROR_INVALID_PARAMETER;
    DWORD subkeys = 0, values = 0;
    LONG status = RegQueryInfoKeyW(marker, nullptr, nullptr, nullptr,
        &subkeys, nullptr, nullptr, &values, nullptr, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS) return status;
    if (subkeys != 0 || values != 4) return ERROR_INVALID_DATA;

    std::wstring owner, recorded_endpoint, operation;
    status = ReadMarkerString(marker, kOwnerValue, &owner);
    if (status == ERROR_SUCCESS)
        status = ReadMarkerString(marker, kEndpointValue, &recorded_endpoint);
    if (status == ERROR_SUCCESS)
        status = ReadMarkerString(marker, kOperationValue, &operation);
    if (status != ERROR_SUCCESS) return status;
    if (owner != kOwnerName || recorded_endpoint != endpoint_id)
        return ERROR_ACCESS_DENIED;

    GUID parsed_operation{};
    if (FAILED(CLSIDFromString(operation.c_str(), &parsed_operation)))
        return ERROR_INVALID_DATA;

    DWORD version = 0, type = 0, bytes = sizeof(version);
    status = RegQueryValueExW(marker, kSchemaValue, nullptr, &type,
        reinterpret_cast<BYTE*>(&version), &bytes);
    if (status != ERROR_SUCCESS) return status;
    if (type != REG_DWORD || bytes != sizeof(version) ||
        version != kSchemaVersion)
        return ERROR_INVALID_DATA;
    *operation_id = operation;
    return ERROR_SUCCESS;
}
}

LONG OpenValidatedOwnedTemporaryKeyForOperation(
    HKEY hive, const std::wstring& temporary_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& expected_class,
    HKEY* temporary_handle, HKEY* marker_handle) {
    if (temporary_handle) *temporary_handle = nullptr;
    if (marker_handle) *marker_handle = nullptr;
    if (!hive || temporary_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || operation_id.size() != 38 ||
        expected_class.size() > 255 ||
        expected_class.find(L'\0') != std::wstring::npos ||
        !temporary_handle || !marker_handle)
        return ERROR_INVALID_PARAMETER;

    GUID parsed_operation{};
    if (FAILED(CLSIDFromString(operation_id.c_str(), &parsed_operation)))
        return ERROR_INVALID_DATA;
    wchar_t canonical_operation[40]{};
    if (!StringFromGUID2(parsed_operation, canonical_operation, 40) ||
        operation_id != canonical_operation)
        return ERROR_INVALID_DATA;

    HKEY temporary = nullptr;
    HKEY marker = nullptr;
    LONG status = RegOpenKeyExW(
        hive, temporary_key_path.c_str(), 0,
        KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_CREATE_SUB_KEY | KEY_ENUMERATE_SUB_KEYS |
            DELETE | READ_CONTROL | WRITE_DAC | WRITE_OWNER,
        &temporary);
    if (status == ERROR_SUCCESS) {
        status = RegOpenKeyExW(hive, marker_key_path.c_str(), 0,
            KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, &marker);
    }

    std::wstring observed_class;
    if (status == ERROR_SUCCESS)
        status = ReadKeyClass(temporary, &observed_class);
    if (status == ERROR_SUCCESS && observed_class != expected_class)
        status = ERROR_ACCESS_DENIED;

    std::wstring marker_operation;
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker, endpoint_id, &marker_operation);
    if (status == ERROR_SUCCESS && marker_operation != operation_id)
        status = ERROR_ACCESS_DENIED;

    if (status != ERROR_SUCCESS) {
        if (marker) RegCloseKey(marker);
        if (temporary) RegCloseKey(temporary);
        return status;
    }
    *temporary_handle = temporary;
    *marker_handle = marker;
    return ERROR_SUCCESS;
}

LONG PublishValidatedTemporaryKeyHandleForOperation(
    HKEY temporary_handle, HKEY marker_handle, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& expected_class,
    const std::wstring& published_name) {
    if (!temporary_handle || !marker_handle || endpoint_id.empty() ||
        operation_id.size() != 38 || expected_class.empty() ||
        published_name.empty() || published_name.find(L'\\') != std::wstring::npos ||
        published_name.find(L'\0') != std::wstring::npos ||
        published_name.size() > (std::numeric_limits<USHORT>::max)() / sizeof(wchar_t))
        return ERROR_INVALID_PARAMETER;
    GUID parsed{};
    if (FAILED(CLSIDFromString(operation_id.c_str(), &parsed)))
        return ERROR_INVALID_DATA;
    wchar_t canonical[40]{};
    if (!StringFromGUID2(parsed, canonical, 40) || operation_id != canonical)
        return ERROR_INVALID_DATA;

    std::wstring observed_class;
    LONG status = ReadKeyClass(temporary_handle, &observed_class);
    if (status == ERROR_SUCCESS && observed_class != expected_class)
        status = ERROR_ACCESS_DENIED;
    std::wstring marker_operation;
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker_handle, endpoint_id, &marker_operation);
    if (status == ERROR_SUCCESS && marker_operation != operation_id)
        status = ERROR_ACCESS_DENIED;
    if (status != ERROR_SUCCESS) return status;

    struct NativeUnicodeString { USHORT Length; USHORT MaximumLength; PWSTR Buffer; };
    using NtRenameKeyFunction = LONG (NTAPI*)(HANDLE, NativeUnicodeString*);
    using RtlNtStatusToDosErrorFunction = ULONG (NTAPI*)(LONG);
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    auto rename_key = ntdll ? reinterpret_cast<NtRenameKeyFunction>(
        GetProcAddress(ntdll, "NtRenameKey")) : nullptr;
    auto status_to_error = ntdll ? reinterpret_cast<RtlNtStatusToDosErrorFunction>(
        GetProcAddress(ntdll, "RtlNtStatusToDosError")) : nullptr;
    if (!rename_key) return ERROR_CALL_NOT_IMPLEMENTED;

    std::wstring destination_name = published_name;
    NativeUnicodeString new_name{};
    new_name.Length = static_cast<USHORT>(destination_name.size() * sizeof(wchar_t));
    new_name.MaximumLength = new_name.Length;
    new_name.Buffer = destination_name.data();
    const LONG native_status = rename_key(temporary_handle, &new_name);
    if (native_status < 0)
        return status_to_error ? static_cast<LONG>(status_to_error(native_status))
                               : ERROR_GEN_FAILURE;

    status = ReadKeyClass(temporary_handle, &observed_class);
    if (status == ERROR_SUCCESS && observed_class != expected_class)
        status = ERROR_ACCESS_DENIED;
    if (status == ERROR_SUCCESS) {
        marker_operation.clear();
        status = ValidateOwnershipMarker(marker_handle, endpoint_id, &marker_operation);
        if (status == ERROR_SUCCESS && marker_operation != operation_id)
            status = ERROR_ACCESS_DENIED;
    }
    return status;
}

LONG PublishOwnedTemporaryKeyForOperation(
    HKEY hive, const std::wstring& temporary_key_path,
    const std::wstring& published_key_path, const std::wstring& marker_key_path,
    const std::wstring& endpoint_id, const std::wstring& operation_id,
    HKEY* published_target_handle) {
    return PublishTemporaryKeyWithClassForOperation(
        hive, temporary_key_path, published_key_path, marker_key_path,
        endpoint_id, operation_id, operation_id, published_target_handle);
}

LONG PublishTemporaryKeyWithClassForOperation(
    HKEY hive,
    const std::wstring& temporary_key_path,
    const std::wstring& published_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    const std::wstring& operation_id,
    const std::wstring& expected_class,
    HKEY* published_target_handle) {
    if (published_target_handle) *published_target_handle = nullptr;
    if (!hive || temporary_key_path.empty() || published_key_path.empty() ||
        marker_key_path.empty() || endpoint_id.empty() ||
        temporary_key_path == published_key_path ||
        operation_id.size() != 38 || expected_class.size() > 255 ||
        expected_class.find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_PARAMETER;

    GUID parsed_operation{};
    if (FAILED(CLSIDFromString(operation_id.c_str(), &parsed_operation)))
        return ERROR_INVALID_DATA;
    wchar_t canonical_operation[40]{};
    if (!StringFromGUID2(parsed_operation, canonical_operation, 40) ||
        operation_id != canonical_operation)
        return ERROR_INVALID_DATA;

    const size_t temporary_slash = temporary_key_path.find_last_of(L'\\');
    const size_t published_slash = published_key_path.find_last_of(L'\\');
    if (temporary_slash == std::wstring::npos ||
        published_slash == std::wstring::npos ||
        temporary_slash != published_slash ||
        CompareStringOrdinal(temporary_key_path.c_str(),
            static_cast<int>(temporary_slash), published_key_path.c_str(),
            static_cast<int>(published_slash), TRUE) != CSTR_EQUAL)
        return ERROR_INVALID_PARAMETER;

    const std::wstring temporary_name = temporary_key_path.substr(temporary_slash + 1);
    const std::wstring published_name = published_key_path.substr(published_slash + 1);
    if (temporary_name != L"MBAPO-Txn-" + operation_id ||
        temporary_name.empty() || published_name.empty() ||
        temporary_name.find(L'\\') != std::wstring::npos ||
        published_name.find(L'\\') != std::wstring::npos ||
        published_name.size() >
            (std::numeric_limits<USHORT>::max)() / sizeof(wchar_t))
        return ERROR_INVALID_DATA;

    HKEY temporary = nullptr;
    HKEY marker = nullptr;
    LONG status = RegOpenKeyExW(
        hive, temporary_key_path.c_str(), 0,
        KEY_WRITE | DELETE | KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS | READ_CONTROL,
        &temporary);
    if (status == ERROR_SUCCESS) {
        status = RegOpenKeyExW(
            hive, marker_key_path.c_str(), 0,
            KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, &marker);
    }

    std::wstring observed_class;
    if (status == ERROR_SUCCESS)
        status = ReadKeyClass(temporary, &observed_class);
    if (status == ERROR_SUCCESS && observed_class != expected_class)
        status = ERROR_ACCESS_DENIED;

    std::wstring marker_operation;
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker, endpoint_id, &marker_operation);
    if (status == ERROR_SUCCESS && marker_operation != operation_id)
        status = ERROR_ACCESS_DENIED;

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (status == ERROR_SUCCESS && g_before_owned_temporary_rename_hook)
        g_before_owned_temporary_rename_hook(
            hive, temporary_key_path, published_key_path);
#endif

    if (status == ERROR_SUCCESS) {
        struct NativeUnicodeString {
            USHORT Length;
            USHORT MaximumLength;
            PWSTR Buffer;
        };
        using NtRenameKeyFunction =
            LONG (NTAPI*)(HANDLE, NativeUnicodeString*);
        using RtlNtStatusToDosErrorFunction = ULONG (NTAPI*)(LONG);
        HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
        auto rename_key = ntdll ? reinterpret_cast<NtRenameKeyFunction>(
            GetProcAddress(ntdll, "NtRenameKey")) : nullptr;
        auto status_to_error = ntdll ?
            reinterpret_cast<RtlNtStatusToDosErrorFunction>(
                GetProcAddress(ntdll, "RtlNtStatusToDosError")) : nullptr;
        if (!rename_key) {
            status = ERROR_CALL_NOT_IMPLEMENTED;
        } else {
            std::wstring destination_name = published_name;
            NativeUnicodeString new_name{};
            new_name.Length = static_cast<USHORT>(
                destination_name.size() * sizeof(wchar_t));
            new_name.MaximumLength = new_name.Length;
            new_name.Buffer = destination_name.data();
            const LONG native_status = rename_key(temporary, &new_name);
            if (native_status < 0) {
                status = status_to_error
                    ? static_cast<LONG>(status_to_error(native_status))
                    : ERROR_GEN_FAILURE;
            }
        }
    }

    // Keep the exact opened key and marker handles through publication
    // verification. A path-based reopen is deliberately not used here.
    if (status == ERROR_SUCCESS) {
        std::wstring final_class;
        status = ReadKeyClass(temporary, &final_class);
        if (status == ERROR_SUCCESS && final_class != expected_class)
            status = ERROR_ACCESS_DENIED;
    }
    if (status == ERROR_SUCCESS) {
        std::wstring final_marker_operation;
        status = ValidateOwnershipMarker(marker, endpoint_id,
                                         &final_marker_operation);
        if (status == ERROR_SUCCESS &&
            final_marker_operation != operation_id)
            status = ERROR_ACCESS_DENIED;
    }

    if (marker) RegCloseKey(marker);
    if (status == ERROR_SUCCESS && published_target_handle) {
        *published_target_handle = temporary;
        temporary = nullptr;
    }
    if (temporary) RegCloseKey(temporary);
    return status;
}

LONG RemovePublishedBaselineOwnershipMarkerForOperation(
    HKEY hive, const std::wstring& published_key_path,
    const std::wstring& marker_key_path, const std::wstring& endpoint_id,
    const std::wstring& operation_id, const std::wstring& expected_class) {
    if (!hive || published_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || published_key_path == marker_key_path ||
        operation_id.size() != 38 || expected_class.size() > 255 ||
        expected_class.find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_PARAMETER;

    GUID parsed_operation{};
    if (FAILED(CLSIDFromString(operation_id.c_str(), &parsed_operation)))
        return ERROR_INVALID_DATA;
    wchar_t canonical_operation[40]{};
    if (!StringFromGUID2(parsed_operation, canonical_operation, 40) ||
        operation_id != canonical_operation)
        return ERROR_INVALID_DATA;

    wchar_t description[] = L"MicBridgeAPO baseline marker finalization";
    HANDLE transaction = CreateTransaction(
        nullptr, nullptr, 0, 0, 0, 0, description);
    if (transaction == INVALID_HANDLE_VALUE) return GetLastError();

    HKEY target = nullptr;
    HKEY marker = nullptr;
    LONG status = RegOpenKeyTransactedW(
        hive, published_key_path.c_str(), 0,
        KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS,
        &target, transaction, nullptr);
    if (status == ERROR_SUCCESS) {
        status = RegOpenKeyTransactedW(
            hive, marker_key_path.c_str(), 0,
            KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS | DELETE,
            &marker, transaction, nullptr);
    }

    if (status == ERROR_SUCCESS) {
        std::wstring observed_class;
        status = ReadKeyClass(target, &observed_class);
        if (status == ERROR_SUCCESS && observed_class != expected_class)
            status = ERROR_ACCESS_DENIED;
    }
    std::wstring recorded_operation;
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker, endpoint_id, &recorded_operation);
    if (status == ERROR_SUCCESS && recorded_operation != operation_id)
        status = ERROR_ACCESS_DENIED;

#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (status == ERROR_SUCCESS && g_before_baseline_marker_removal_hook)
        g_before_baseline_marker_removal_hook(
            hive, published_key_path, marker_key_path);
#endif

    if (status == ERROR_SUCCESS) {
        using NtDeleteKeyFunction = LONG (NTAPI*)(HANDLE);
        using RtlNtStatusToDosErrorFunction = ULONG (NTAPI*)(LONG);
        HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
        auto delete_key = ntdll ? reinterpret_cast<NtDeleteKeyFunction>(
            GetProcAddress(ntdll, "NtDeleteKey")) : nullptr;
        auto status_to_error = ntdll ? reinterpret_cast<RtlNtStatusToDosErrorFunction>(
            GetProcAddress(ntdll, "RtlNtStatusToDosError")) : nullptr;
        if (!delete_key) {
            status = ERROR_CALL_NOT_IMPLEMENTED;
        } else {
            const LONG native_status = delete_key(marker);
            if (native_status < 0) {
                status = status_to_error
                    ? static_cast<LONG>(status_to_error(native_status))
                    : ERROR_GEN_FAILURE;
            }
        }
    }

    if (target) RegCloseKey(target);
    if (marker) RegCloseKey(marker);
    if (status == ERROR_SUCCESS) {
        if (!CommitTransaction(transaction)) {
            status = GetLastError();
            if (status == ERROR_SUCCESS) status = ERROR_GEN_FAILURE;
        }
    }
    if (status != ERROR_SUCCESS) RollbackTransaction(transaction);
    CloseHandle(transaction);
    return status;
}

LONG ReadOwnershipMarkerOperationId(
    HKEY hive, const std::wstring& marker_key_path,
    const std::wstring& endpoint_id, std::wstring* operation_id) {
    if (operation_id) operation_id->clear();
    if (!hive || marker_key_path.empty() || endpoint_id.empty() || !operation_id)
        return ERROR_INVALID_PARAMETER;
    HKEY marker = nullptr;
    LONG status = RegOpenKeyExW(
        hive, marker_key_path.c_str(), 0,
        KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, &marker);
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker, endpoint_id, operation_id);
    if (marker) RegCloseKey(marker);
    if (status != ERROR_SUCCESS) operation_id->clear();
    return status;
}

LONG RemoveOrphanOwnershipMarkerForOperation(
    HKEY hive, const std::wstring& marker_key_path,
    const std::wstring& endpoint_id, const std::wstring& operation_id) {
    if (!hive || marker_key_path.empty() || endpoint_id.empty() ||
        operation_id.size() != 38)
        return ERROR_INVALID_PARAMETER;
    GUID parsed_operation{};
    if (FAILED(CLSIDFromString(operation_id.c_str(), &parsed_operation)))
        return ERROR_INVALID_DATA;
    wchar_t canonical_operation[40]{};
    if (!StringFromGUID2(parsed_operation, canonical_operation, 40) ||
        operation_id != canonical_operation)
        return ERROR_INVALID_DATA;
    wchar_t description[] = L"MicBridgeAPO orphan ownership marker cleanup";
    HANDLE transaction = CreateTransaction(nullptr, nullptr, 0, 0, 0, 0, description);
    if (transaction == INVALID_HANDLE_VALUE) return GetLastError();
    HKEY marker = nullptr;
    LONG status = RegOpenKeyTransactedW(
        hive, marker_key_path.c_str(), 0,
        KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS | DELETE,
        &marker, transaction, nullptr);
    std::wstring recorded_operation;
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker, endpoint_id, &recorded_operation);
    if (status == ERROR_SUCCESS && recorded_operation != operation_id)
        status = ERROR_ACCESS_DENIED;
    // Delete only the marker opened and validated above. This path never
    // opens, recreates, rewrites, or deletes the published FxProperties key.
    if (status == ERROR_SUCCESS) {
        using NtDeleteKeyFunction = LONG (NTAPI*)(HANDLE);
        using RtlNtStatusToDosErrorFunction = ULONG (NTAPI*)(LONG);
        HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
        auto delete_key = ntdll ? reinterpret_cast<NtDeleteKeyFunction>(
            GetProcAddress(ntdll, "NtDeleteKey")) : nullptr;
        auto status_to_error = ntdll ? reinterpret_cast<RtlNtStatusToDosErrorFunction>(
            GetProcAddress(ntdll, "RtlNtStatusToDosError")) : nullptr;
        if (!delete_key) status = ERROR_CALL_NOT_IMPLEMENTED;
        else {
            const LONG native_status = delete_key(marker);
            if (native_status < 0)
                status = status_to_error
                    ? static_cast<LONG>(status_to_error(native_status))
                    : ERROR_GEN_FAILURE;
        }
    }
    if (marker) RegCloseKey(marker);
    if (status == ERROR_SUCCESS && !CommitTransaction(transaction)) {
        status = GetLastError();
        if (status == ERROR_SUCCESS) status = ERROR_GEN_FAILURE;
    }
    if (status != ERROR_SUCCESS) RollbackTransaction(transaction);
    CloseHandle(transaction);
    return status;
}

LONG RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    bool* target_absent) {
    if (!hive || target_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || !target_absent ||
        target_key_path == marker_key_path)
        return ERROR_INVALID_PARAMETER;
    *target_absent = false;

    HKEY probe = nullptr;
    LONG status = RegOpenKeyExW(hive, target_key_path.c_str(), 0, KEY_READ, &probe);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
        *target_absent = true;
        return ERROR_SUCCESS;
    }
    if (status != ERROR_SUCCESS) return status;
    RegCloseKey(probe);

    wchar_t transaction_description[] = L"MicBridgeAPO endpoint ownership cleanup";
    HANDLE transaction = CreateTransaction(
        nullptr, nullptr, 0, 0, 0, 0, transaction_description);
    if (transaction == INVALID_HANDLE_VALUE) return GetLastError();

    HKEY target = nullptr;
    HKEY marker = nullptr;
    status = RegOpenKeyTransactedW(hive, target_key_path.c_str(), 0,
        KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS | DELETE,
        &target, transaction, nullptr);
    if (status == ERROR_SUCCESS)
        status = RegOpenKeyTransactedW(hive, marker_key_path.c_str(), 0,
            KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS | DELETE,
            &marker, transaction, nullptr);
    std::wstring recorded_operation;
    if (status == ERROR_SUCCESS)
        status = ValidateOwnershipMarker(marker, endpoint_id, &recorded_operation);
    if (status == ERROR_SUCCESS) {
        std::wstring observed_class;
        status = ReadKeyClass(target, &observed_class);
        if (status == ERROR_SUCCESS && observed_class != recorded_operation)
            status = ERROR_ACCESS_DENIED;
    }

    if (status == ERROR_SUCCESS) {
        DWORD subkeys = 0, values = 0;
        status = RegQueryInfoKeyW(target, nullptr, nullptr, nullptr,
            &subkeys, nullptr, nullptr, &values, nullptr, nullptr, nullptr, nullptr);
        if (status == ERROR_SUCCESS && (subkeys != 0 || values != 0))
            status = ERROR_DIR_NOT_EMPTY;
    }

    if (target) RegCloseKey(target);
    if (marker) RegCloseKey(marker);

    if (status == ERROR_SUCCESS) {
        status = RegDeleteKeyTransactedW(
            hive, target_key_path.c_str(), 0, 0, transaction, nullptr);
    }
    if (status == ERROR_SUCCESS) {
        status = RegDeleteKeyTransactedW(
            hive, marker_key_path.c_str(), 0, 0, transaction, nullptr);
    }

    if (status == ERROR_SUCCESS) {
        if (!CommitTransaction(transaction)) {
            status = GetLastError();
            if (status == ERROR_SUCCESS) status = ERROR_GEN_FAILURE;
        }
    }
    if (status != ERROR_SUCCESS) {
        RollbackTransaction(transaction);
    } else {
        *target_absent = true;
    }
    CloseHandle(transaction);
    return status;
}

} // namespace micbridge::platform::windows
