#include "platform/windows/registry_ownership_transaction.h"

#include <ktmw32.h>
#include <objbase.h>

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
}

LONG CreateRegistryKeyWithOwnershipMarker(
    HKEY hive,
    const std::wstring& target_key_path,
    const std::wstring& marker_key_path,
    const std::wstring& endpoint_id,
    std::wstring* operation_id) {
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
        hive, target_key_path.c_str(), 0, nullptr, REG_OPTION_NON_VOLATILE,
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

    if (status == ERROR_SUCCESS)
        status = WriteString(marker, kOwnerValue, kOwnerName);
    if (status == ERROR_SUCCESS)
        status = WriteString(marker, kEndpointValue, endpoint_id);
    if (status == ERROR_SUCCESS)
        status = WriteString(marker, kOperationValue, operation_text);
    if (status == ERROR_SUCCESS)
        status = WriteDword(marker, kSchemaValue, kSchemaVersion);

    if (target) RegCloseKey(target);
    if (marker) RegCloseKey(marker);

    if (status == ERROR_SUCCESS) {
        if (!CommitTransaction(transaction)) {
            status = GetLastError();
            if (status == ERROR_SUCCESS) status = ERROR_GEN_FAILURE;
        }
    }
    if (status != ERROR_SUCCESS)
        RollbackTransaction(transaction);
    CloseHandle(transaction);

    if (status == ERROR_SUCCESS)
        *operation_id = operation_text;
    return status;
}

} // namespace micbridge::platform::windows
