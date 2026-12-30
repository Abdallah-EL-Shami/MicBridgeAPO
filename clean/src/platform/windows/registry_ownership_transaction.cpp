#include "platform/windows/registry_ownership_transaction.h"

#include <ktmw32.h>
#include <objbase.h>
#include <cwchar>
#include <cstdio>

namespace micbridge::platform::windows {
namespace {
constexpr wchar_t kOwnerValue[] = L"Owner";
constexpr wchar_t kEndpointValue[] = L"EndpointId";
constexpr wchar_t kOperationValue[] = L"OperationId";
constexpr wchar_t kSchemaValue[] = L"SchemaVersion";
constexpr wchar_t kOwnerName[] = L"MicBridgeAPO";
constexpr DWORD kSchemaVersion = 1;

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

LONG ReadKeyClass(HKEY key, std::wstring* key_class) {
    if (!key || !key_class) return ERROR_INVALID_PARAMETER;
    wchar_t buffer[64]{};
    DWORD chars = static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0]));
    const LONG status = RegQueryInfoKeyW(
        key, buffer, &chars, nullptr, nullptr, nullptr, nullptr,
        nullptr, nullptr, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS) return status;
    if (chars == 0 || chars >= sizeof(buffer) / sizeof(buffer[0]))
        return ERROR_INVALID_DATA;
    *key_class = std::wstring(buffer, chars);
    if (key_class->find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_DATA;
    return ERROR_SUCCESS;
}
}

LONG CreateRegistryKeyWithOwnershipMarker(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    std::wstring* operation_id,
    HKEY* created_target_handle) {
    if (created_target_handle) *created_target_handle = nullptr;
    if (operation_id) operation_id->clear();
    if (!hive || target_key_path.empty() || marker_key_path.empty() ||
        endpoint_id.empty() || !operation_id ||
        target_key_path == marker_key_path)
        return ERROR_INVALID_PARAMETER;

    GUID operation{};
    HRESULT guid_status = CoCreateGuid(&operation);
    if (FAILED(guid_status)) return HRESULT_CODE(guid_status);
    wchar_t operation_text[40]{};
    if (StringFromGUID2(operation, operation_text,
                        static_cast<int>(sizeof(operation_text) /
                                         sizeof(operation_text[0]))) == 0)
        return ERROR_INVALID_DATA;

    wchar_t transaction_description[] = L"MicBridgeAPO endpoint ownership";
    HANDLE transaction = CreateTransaction(
        nullptr, nullptr, 0, 0, 0, 0, transaction_description);
    if (transaction == INVALID_HANDLE_VALUE)
        return GetLastError();

    HKEY target = nullptr;
    HKEY marker = nullptr;
    DWORD target_disposition = 0;
    DWORD marker_disposition = 0;
    LONG status = RegCreateKeyTransactedW(
        hive, target_key_path.c_str(), 0, operation_text, REG_OPTION_NON_VOLATILE,
        KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_CREATE_SUB_KEY | DELETE,
        nullptr, &target, &target_disposition, transaction, nullptr);

    if (status == ERROR_SUCCESS &&
        target_disposition != REG_CREATED_NEW_KEY)
        status = ERROR_ALREADY_EXISTS;

    if (status == ERROR_SUCCESS) {
        status = RegCreateKeyTransactedW(
            hive, marker_key_path.c_str(), 0, nullptr, REG_OPTION_NON_VOLATILE,
            KEY_QUERY_VALUE | KEY_SET_VALUE | DELETE,
            nullptr, &marker, &marker_disposition, transaction, nullptr);
        if (status == ERROR_SUCCESS &&
            marker_disposition != REG_CREATED_NEW_KEY)
            status = ERROR_ALREADY_EXISTS;
    }

    if (status == ERROR_SUCCESS) {
        std::wstring observed_class;
        status = ReadKeyClass(target, &observed_class);
        if (status == ERROR_SUCCESS && observed_class != operation_text)
            status = ERROR_INVALID_DATA;
    }

    if (status == ERROR_SUCCESS)
        status = WriteString(marker, kOwnerValue, kOwnerName);
    if (status == ERROR_SUCCESS)
        status = WriteString(marker, kEndpointValue, endpoint_id);
    if (status == ERROR_SUCCESS)
        status = WriteString(marker, kOperationValue, operation_text);
    if (status == ERROR_SUCCESS)
        status = WriteDword(marker, kSchemaValue, kSchemaVersion);

    // The target handle is retained only when the caller explicitly asks
    // for it. Legacy callers keep the original close-before-commit lifecycle.
    // Callers requesting the handle receive this exact transaction handle,
    // avoiding a path reopen that could select a same-name replacement.
    if (marker) RegCloseKey(marker);
    if (!created_target_handle && target) {
        RegCloseKey(target);
        target = nullptr;
    }

    if (status == ERROR_SUCCESS) {
        if (!CommitTransaction(transaction)) {
            status = GetLastError();
            if (status == ERROR_SUCCESS) status = ERROR_GEN_FAILURE;
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
            std::fwprintf(stderr,
                L"RegistryOwnership.Create.CommitFailed win32=%lu handle_requested=%u target_handle_open=%u\\n",
                static_cast<unsigned long>(status),
                created_target_handle ? 1u : 0u, target ? 1u : 0u);
#endif
        }
    } else {
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
        std::fwprintf(stderr,
            L"RegistryOwnership.Create.PreCommitFailed win32=%lu handle_requested=%u target_handle_open=%u\\n",
            static_cast<unsigned long>(status),
            created_target_handle ? 1u : 0u, target ? 1u : 0u);
#endif
    }
    if (status != ERROR_SUCCESS)
        RollbackTransaction(transaction);
    CloseHandle(transaction);

    if (status == ERROR_SUCCESS) {
        *operation_id = operation_text;
        if (created_target_handle) {
            *created_target_handle = target;
            target = nullptr;
        }
    }
    if (target) RegCloseKey(target);
#ifdef MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS
    if (status != ERROR_SUCCESS)
        std::fwprintf(stderr,
            L"RegistryOwnership.Create.ReturnFailure win32=%lu\\n",
            static_cast<unsigned long>(status));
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
