#include "platform/windows/registry_ownership_transaction.h"
#include "platform/windows/windows_endpoint_registry.h"

#include <objbase.h>
#include <cstdio>
#include <string>

namespace {
int failures = 0;
#define CHECK(x) do { if (!(x)) { ++failures; std::printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)

std::wstring GuidText() {
    GUID id{};
    if (FAILED(CoCreateGuid(&id))) return {};
    wchar_t text[40]{};
    if (!StringFromGUID2(id, text, 40)) return {};
    return text;
}

bool KeyExists(const std::wstring& path) {
    HKEY key = nullptr;
    const LONG status = RegOpenKeyExW(HKEY_CURRENT_USER, path.c_str(), 0,
                                      KEY_READ, &key);
    if (key) RegCloseKey(key);
    return status == ERROR_SUCCESS;
}

bool ReadKeyClass(HKEY key, std::wstring* key_class) {
    wchar_t buffer[64]{};
    DWORD chars = static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0]));
    const LONG status = RegQueryInfoKeyW(
        key, buffer, &chars, nullptr, nullptr, nullptr, nullptr,
        nullptr, nullptr, nullptr, nullptr, nullptr);
    if (status != ERROR_SUCCESS || chars == 0 ||
        chars >= sizeof(buffer) / sizeof(buffer[0])) return false;
    *key_class = std::wstring(buffer, chars);
    return true;
}

bool DeleteSingleKey(const std::wstring& path) {
    return RegDeleteKeyW(HKEY_CURRENT_USER, path.c_str()) == ERROR_SUCCESS;
}

bool ReadString(HKEY key, const wchar_t* name, std::wstring* value) {
    DWORD type = 0, bytes = 0;
    if (RegQueryValueExW(key, name, nullptr, &type, nullptr, &bytes) != ERROR_SUCCESS ||
        type != REG_SZ || bytes < sizeof(wchar_t) || bytes % sizeof(wchar_t) != 0)
        return false;
    std::wstring result(bytes / sizeof(wchar_t), L'\0');
    if (RegQueryValueExW(key, name, nullptr, &type,
            reinterpret_cast<BYTE*>(result.data()), &bytes) != ERROR_SUCCESS)
        return false;
    if (!result.empty() && result.back() == L'\0') result.pop_back();
    *value = std::move(result);
    return true;
}

void DeleteTree(const std::wstring& path) {
    RegDeleteTreeW(HKEY_CURRENT_USER, path.c_str());
}

LONG replacement_delete_status = ERROR_GEN_FAILURE;
LONG replacement_create_status = ERROR_GEN_FAILURE;
LONG temporary_rename_status = ERROR_GEN_FAILURE;
LONG replacement_temp_create_status = ERROR_GEN_FAILURE;
std::wstring replacement_temp_held_path;

void ReplaceTemporaryPathBeforeHandleRename(
    HKEY hive, const std::wstring& temporary_path,
    const std::wstring&) {
    const size_t slash = temporary_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return;
    const std::wstring parent_path = temporary_path.substr(0, slash);
    const std::wstring temporary_name = temporary_path.substr(slash + 1);
    HKEY parent = nullptr;
    if (RegOpenKeyExW(hive, parent_path.c_str(), 0,
                      KEY_CREATE_SUB_KEY | KEY_ENUMERATE_SUB_KEYS,
                      &parent) != ERROR_SUCCESS)
        return;
    replacement_temp_held_path = parent_path + L"\\MBAPO-Txn-held";
    temporary_rename_status = RegRenameKey(
        parent, temporary_name.c_str(), L"MBAPO-Txn-held");
    RegCloseKey(parent);
    HKEY replacement = nullptr;
    DWORD disposition = 0;
    replacement_temp_create_status = RegCreateKeyExW(
        hive, temporary_path.c_str(), 0, nullptr, 0, KEY_READ | KEY_WRITE,
        nullptr, &replacement, &disposition);
    if (replacement) RegCloseKey(replacement);
}

void ReplaceCommittedTargetBeforeOpen(HKEY hive, const std::wstring& path) {
    replacement_delete_status = RegDeleteKeyW(hive, path.c_str());
    HKEY replacement = nullptr;
    DWORD disposition = 0;
    replacement_create_status = RegCreateKeyExW(
        hive, path.c_str(), 0, nullptr, 0, KEY_READ | KEY_WRITE,
        nullptr, &replacement, &disposition);
    if (replacement) RegCloseKey(replacement);
}

void TestSameNameReplacementBeforeCommittedHandleOpenIsRejected() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    HKEY returned_target = nullptr;

    replacement_delete_status = ERROR_GEN_FAILURE;
    replacement_create_status = ERROR_GEN_FAILURE;
    micbridge::platform::windows::SetBeforeCommittedTargetOpenHookForTesting(
        ReplaceCommittedTargetBeforeOpen);
    const LONG status =
        micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
            HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-REPLACEMENT}",
            &operation, &returned_target);
    micbridge::platform::windows::SetBeforeCommittedTargetOpenHookForTesting(
        nullptr);

    CHECK(replacement_delete_status == ERROR_SUCCESS);
    CHECK(replacement_create_status == ERROR_SUCCESS);
    CHECK(status != ERROR_SUCCESS);
    CHECK(returned_target == nullptr);
    CHECK(operation.empty());
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));

    HKEY replacement = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
                        KEY_QUERY_VALUE | KEY_SET_VALUE, &replacement) ==
          ERROR_SUCCESS);
    if (replacement) {
        DWORD subkeys = 0, values = 0;
        CHECK(RegQueryInfoKeyW(replacement, nullptr, nullptr, nullptr,
              &subkeys, nullptr, nullptr, &values, nullptr, nullptr,
              nullptr, nullptr) == ERROR_SUCCESS);
        CHECK(subkeys == 0 && values == 0);
        RegCloseKey(replacement);
    }
    DeleteTree(base);
}

void TestJournalOperationIdIsUsedForOwnershipClassAndMarker() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\MBAPO-Txn-" +
        L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    const std::wstring endpoint =
        L"{0.0.1.12345678}.{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring operation =
        L"{12345678-1234-1234-1234-123456789ABC}";
    HKEY created = nullptr;
    const LONG status =
        micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperation(
            HKEY_CURRENT_USER, target, marker, endpoint, operation, &created);
    CHECK(status == ERROR_SUCCESS);
    CHECK(created != nullptr);
    if (created) {
        std::wstring observed_class;
        CHECK(ReadKeyClass(created, &observed_class));
        CHECK(observed_class == operation);
        RegCloseKey(created);
    }
    HKEY marker_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0,
                        KEY_QUERY_VALUE, &marker_key) == ERROR_SUCCESS);
    if (marker_key) {
        std::wstring recorded_operation;
        CHECK(ReadString(marker_key, L"OperationId", &recorded_operation));
        CHECK(recorded_operation == operation);
        RegCloseKey(marker_key);
    }
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);

    const std::wstring invalid_base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const LONG invalid_status =
        micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperation(
            HKEY_CURRENT_USER, invalid_base + L"\\Temporary",
            invalid_base + L"\\Ownership\\Endpoint", endpoint,
            L"{NOT-A-GUID}", nullptr);
    CHECK(invalid_status == ERROR_INVALID_DATA);
    CHECK(!KeyExists(invalid_base + L"\\Temporary"));
    CHECK(!KeyExists(invalid_base + L"\\Ownership"));
    DeleteTree(invalid_base);
}

void TestPublishUsesValidatedTemporaryHandleWhenItsPathIsReplaced() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring operation =
        L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring endpoint = L"{ENDPOINT-TEMP-REPLACEMENT}";
    const std::wstring temporary = base + L"\\MBAPO-Txn-" + operation;
    const std::wstring published = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    HKEY created = nullptr;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation, &created) ==
        ERROR_SUCCESS);
    if (created) RegCloseKey(created);

    temporary_rename_status = ERROR_GEN_FAILURE;
    replacement_temp_create_status = ERROR_GEN_FAILURE;
    replacement_temp_held_path.clear();
    micbridge::platform::windows::SetBeforeOwnedTemporaryRenameHookForTesting(
        ReplaceTemporaryPathBeforeHandleRename);
    HKEY published_handle = nullptr;
    const LONG status =
        micbridge::platform::windows::PublishOwnedTemporaryKeyForOperation(
            HKEY_CURRENT_USER, temporary, published, marker, endpoint,
            operation, &published_handle);
    micbridge::platform::windows::SetBeforeOwnedTemporaryRenameHookForTesting(
        nullptr);

    CHECK(temporary_rename_status == ERROR_SUCCESS);
    CHECK(replacement_temp_create_status == ERROR_SUCCESS);
    CHECK(status == ERROR_SUCCESS);
    CHECK(published_handle != nullptr);
    if (published_handle) {
        std::wstring observed_class;
        CHECK(ReadKeyClass(published_handle, &observed_class));
        CHECK(observed_class == operation);
        RegCloseKey(published_handle);
    }
    CHECK(KeyExists(published));
    CHECK(KeyExists(temporary)); // foreign replacement is untouched
    CHECK(!KeyExists(replacement_temp_held_path));
    CHECK(KeyExists(marker));
    HKEY replacement = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, temporary.c_str(), 0,
                        KEY_READ, &replacement) == ERROR_SUCCESS);
    if (replacement) {
        std::wstring replacement_class;
        CHECK(!ReadKeyClass(replacement, &replacement_class));
        RegCloseKey(replacement);
    }
    DeleteTree(base);
}

void TestPublishNeverOverwritesAnExistingFxPropertiesKey() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring operation =
        L"{ABCDEF12-3456-7890-ABCD-EF1234567890}";
    const std::wstring endpoint = L"{ENDPOINT-PUBLISH-COLLISION}";
    const std::wstring temporary = base + L"\\MBAPO-Txn-" + operation;
    const std::wstring published = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    HKEY created = nullptr;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation, &created) ==
        ERROR_SUCCESS);
    if (created) RegCloseKey(created);

    HKEY foreign = nullptr;
    DWORD disposition = 0;
    CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, published.c_str(), 0, nullptr, 0,
        KEY_READ | KEY_WRITE, nullptr, &foreign, &disposition) == ERROR_SUCCESS);
    if (foreign) {
        const wchar_t value[] = L"foreign";
        CHECK(RegSetValueExW(foreign, L"ForeignValue", 0, REG_SZ,
            reinterpret_cast<const BYTE*>(value), sizeof(value)) == ERROR_SUCCESS);
        RegCloseKey(foreign);
    }

    HKEY published_handle = nullptr;
    const LONG status =
        micbridge::platform::windows::PublishOwnedTemporaryKeyForOperation(
            HKEY_CURRENT_USER, temporary, published, marker, endpoint,
            operation, &published_handle);
    CHECK(status != ERROR_SUCCESS);
    CHECK(published_handle == nullptr);
    CHECK(KeyExists(temporary));
    CHECK(KeyExists(published));
    CHECK(KeyExists(marker));
    HKEY foreign_check = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, published.c_str(), 0,
                        KEY_QUERY_VALUE, &foreign_check) == ERROR_SUCCESS);
    if (foreign_check) {
        std::wstring observed;
        CHECK(ReadString(foreign_check, L"ForeignValue", &observed));
        CHECK(observed == L"foreign");
        RegCloseKey(foreign_check);
    }
    DeleteTree(base);
}

void TestTargetAndMarkerAreCreatedTogether() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    const LONG status = micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker,
        L"{0.0.1.12345678}.{12345678-1234-1234-1234-123456789ABC}",
        &operation);
    CHECK(status == ERROR_SUCCESS);
    CHECK(!operation.empty());
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    HKEY target_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
                        KEY_QUERY_VALUE, &target_key) == ERROR_SUCCESS);
    if (target_key) {
        std::wstring target_class;
        CHECK(ReadKeyClass(target_key, &target_class));
        CHECK(target_class == operation);
        RegCloseKey(target_key);
    }

    HKEY key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0, KEY_READ, &key) == ERROR_SUCCESS);
    if (key) {
        std::wstring owner, endpoint, recorded_operation;
        DWORD version = 0, type = 0, bytes = sizeof(version);
        CHECK(ReadString(key, L"Owner", &owner) && owner == L"MicBridgeAPO");
        CHECK(ReadString(key, L"EndpointId", &endpoint) &&
              endpoint == L"{0.0.1.12345678}.{12345678-1234-1234-1234-123456789ABC}");
        CHECK(ReadString(key, L"OperationId", &recorded_operation) &&
              recorded_operation == operation);
        CHECK(RegQueryValueExW(key, L"SchemaVersion", nullptr, &type,
              reinterpret_cast<BYTE*>(&version), &bytes) == ERROR_SUCCESS);
        CHECK(type == REG_DWORD && version == 1);
        RegCloseKey(key);
    }
    DeleteTree(base);
}


void TestRecreatedTargetWithoutClassIsPreserved() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-RECREATE}", &operation) == ERROR_SUCCESS);
    CHECK(DeleteSingleKey(target));
    HKEY replacement = nullptr;
    CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, target.c_str(), 0, nullptr, 0,
        KEY_READ | KEY_WRITE, nullptr, &replacement, nullptr) == ERROR_SUCCESS);
    if (replacement) RegCloseKey(replacement);
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-RECREATE}", &absent) != ERROR_SUCCESS);
    CHECK(!absent);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);
}

void TestRecreatedTargetWithDifferentClassIsPreserved() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-OTHER-CLASS}", &operation) == ERROR_SUCCESS);
    CHECK(DeleteSingleKey(target));
    const std::wstring replacement_class = GuidText();
    HKEY replacement = nullptr;
    CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
        const_cast<wchar_t*>(replacement_class.c_str()), 0,
        KEY_READ | KEY_WRITE, nullptr, &replacement, nullptr) == ERROR_SUCCESS);
    if (replacement) RegCloseKey(replacement);
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-OTHER-CLASS}", &absent) ==
        ERROR_ACCESS_DENIED);
    CHECK(!absent);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);
}

void TestMissingTargetPreservesOwnershipMarker() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-MISSING-TARGET}",
        &operation) == ERROR_SUCCESS);
    CHECK(DeleteSingleKey(target));
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-MISSING-TARGET}",
        &absent) == ERROR_SUCCESS);
    CHECK(absent);
    CHECK(!KeyExists(target));
    // The marker is retained when its target has disappeared: it is not
    // evidence that a subsequently-created replacement belongs to us.
    CHECK(KeyExists(marker));
    DeleteTree(base);
}

void TestExistingTargetIsNeverClaimed() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    HKEY key = nullptr;
    CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, target.c_str(), 0, nullptr, 0,
        KEY_READ | KEY_WRITE, nullptr, &key, nullptr) == ERROR_SUCCESS);
    if (key) RegCloseKey(key);

    std::wstring operation;
    const LONG status = micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT}", &operation);
    CHECK(status == ERROR_ALREADY_EXISTS);
    CHECK(!KeyExists(marker));
    DeleteTree(base);
}

void TestExistingMarkerPreventsClaimingTarget() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    HKEY key = nullptr;
    CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0, nullptr, 0,
        KEY_READ | KEY_WRITE, nullptr, &key, nullptr) == ERROR_SUCCESS);
    if (key) RegCloseKey(key);

    std::wstring operation;
    const LONG status = micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT}", &operation);
    CHECK(status == ERROR_ALREADY_EXISTS);
    CHECK(!KeyExists(target));
    DeleteTree(base);
}


void TestOwnedEmptyTargetAndMarkerAreDeletedTogether() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-REMOVE}", &operation) == ERROR_SUCCESS);
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-REMOVE}", &absent) == ERROR_SUCCESS);
    CHECK(absent);
    CHECK(!KeyExists(target));
    CHECK(!KeyExists(marker));
    DeleteTree(base);
}

void TestUnownedTargetIsNeverDeleted() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    HKEY key = nullptr;
    CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, target.c_str(), 0, nullptr, 0,
        KEY_READ | KEY_WRITE, nullptr, &key, nullptr) == ERROR_SUCCESS);
    if (key) RegCloseKey(key);
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-REMOVE}", &absent) != ERROR_SUCCESS);
    CHECK(!absent);
    CHECK(KeyExists(target));
    DeleteTree(base);
}

void TestOwnershipEndpointMismatchNeverDeletesTarget() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ORIGINAL-ENDPOINT}", &operation) == ERROR_SUCCESS);
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{OTHER-ENDPOINT}", &absent) != ERROR_SUCCESS);
    CHECK(!absent);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);
}

void TestNonEmptyOwnedTargetIsPreserved() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-NONEMPTY}", &operation) == ERROR_SUCCESS);
    HKEY key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0, KEY_SET_VALUE, &key) == ERROR_SUCCESS);
    if (key) {
        const DWORD value = 7;
        CHECK(RegSetValueExW(key, L"ExternalValue", 0, REG_DWORD,
            reinterpret_cast<const BYTE*>(&value), sizeof(value)) == ERROR_SUCCESS);
        RegCloseKey(key);
    }
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-NONEMPTY}", &absent) == ERROR_DIR_NOT_EMPTY);
    CHECK(!absent);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);
}


void TestInvalidMarkerSchemaNeverDeletesOwnedTarget() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-BAD-SCHEMA}",
        &operation) == ERROR_SUCCESS);

    HKEY marker_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0,
                        KEY_SET_VALUE, &marker_key) == ERROR_SUCCESS);
    if (marker_key) {
        const DWORD unsupported_schema = 2;
        CHECK(RegSetValueExW(marker_key, L"SchemaVersion", 0, REG_DWORD,
            reinterpret_cast<const BYTE*>(&unsupported_schema),
            sizeof(unsupported_schema)) == ERROR_SUCCESS);
        RegCloseKey(marker_key);
    }

    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-BAD-SCHEMA}",
        &absent) == ERROR_INVALID_DATA);
    CHECK(!absent);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);
}


void TestTamperedOperationMarkerNeverDeletesTarget() {
    const std::wstring base = L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-TAMPERED-OPERATION}",
        &operation) == ERROR_SUCCESS);

    const std::wstring replacement_operation = GuidText();
    HKEY marker_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0,
                        KEY_SET_VALUE, &marker_key) == ERROR_SUCCESS);
    if (marker_key) {
        const DWORD bytes = static_cast<DWORD>(
            (replacement_operation.size() + 1) * sizeof(wchar_t));
        CHECK(RegSetValueExW(marker_key, L"OperationId", 0, REG_SZ,
            reinterpret_cast<const BYTE*>(replacement_operation.c_str()),
            bytes) == ERROR_SUCCESS);
        RegCloseKey(marker_key);
    }

    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-TAMPERED-OPERATION}",
        &absent) == ERROR_ACCESS_DENIED);
    CHECK(!absent);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    DeleteTree(base);
}

LONG marker_rename_status = ERROR_GEN_FAILURE;
LONG marker_replacement_create_status = ERROR_GEN_FAILURE;
std::wstring renamed_marker_path;

void ReplaceMarkerPathAfterValidatedOpen(
    HKEY hive, const std::wstring&,
    const std::wstring& marker_path) {
    const size_t slash = marker_path.find_last_of(L'\\');
    if (slash == std::wstring::npos) return;
    const std::wstring parent = marker_path.substr(0, slash);
    const std::wstring name = marker_path.substr(slash + 1);
    HKEY parent_key = nullptr;
    if (RegOpenKeyExW(hive, parent.c_str(), 0,
        KEY_CREATE_SUB_KEY | KEY_ENUMERATE_SUB_KEYS, &parent_key) != ERROR_SUCCESS)
        return;
    renamed_marker_path = parent + L"\\Ownership-held";
    marker_rename_status = RegRenameKey(parent_key, name.c_str(), L"Ownership-held");
    RegCloseKey(parent_key);
    HKEY replacement = nullptr;
    DWORD disposition = 0;
    marker_replacement_create_status = RegCreateKeyExW(
        hive, marker_path.c_str(), 0, nullptr, 0, KEY_READ | KEY_WRITE,
        nullptr, &replacement, &disposition);
    if (replacement) {
        const wchar_t foreign[] = L"Foreign";
        RegSetValueExW(replacement, L"Owner", 0, REG_SZ,
            reinterpret_cast<const BYTE*>(foreign), sizeof(foreign));
        RegCloseKey(replacement);
    }
}

void TestBaselineMarkerRemovalRejectsClassAndOperationMismatch() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring temporary = base + L"\\MBAPO-Txn-" +
        L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    const std::wstring endpoint =
        L"{0.0.1.12345678}.{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring operation = L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring other_operation = L"{87654321-4321-4321-4321-CBA987654321}";
    const std::wstring original_class = L"WindowsOriginalFxClass";
    HKEY created = nullptr;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &created) == ERROR_SUCCESS);
    if (created) RegCloseKey(created);
    HKEY published = nullptr;
    CHECK(micbridge::platform::windows::PublishTemporaryKeyWithClassForOperation(
        HKEY_CURRENT_USER, temporary, target, marker, endpoint, operation,
        original_class, &published) == ERROR_SUCCESS);
    if (published) RegCloseKey(published);

    CHECK(micbridge::platform::windows::RemovePublishedBaselineOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, target, marker, endpoint, operation,
        L"DifferentOriginalClass") == ERROR_ACCESS_DENIED);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));

    CHECK(micbridge::platform::windows::RemovePublishedBaselineOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, target, marker, endpoint, other_operation,
        original_class) == ERROR_ACCESS_DENIED);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));

    HKEY target_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
        KEY_QUERY_VALUE, &target_key) == ERROR_SUCCESS);
    if (target_key) {
        std::wstring observed_class;
        CHECK(ReadKeyClass(target_key, &observed_class));
        CHECK(observed_class == original_class);
        RegCloseKey(target_key);
    }

    CHECK(micbridge::platform::windows::RemovePublishedBaselineOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, target, marker, endpoint, operation,
        original_class) == ERROR_SUCCESS);
    CHECK(KeyExists(target));
    CHECK(!KeyExists(marker));
    DeleteTree(base);
}

void TestBaselineMarkerRemovalUsesValidatedMarkerHandle() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring temporary = base + L"\\MBAPO-Txn-" +
        L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    const std::wstring endpoint =
        L"{0.0.1.12345678}.{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring operation = L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring original_class = L"WindowsOriginalFxClass";
    HKEY created = nullptr;
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, &created) == ERROR_SUCCESS);
    if (created) RegCloseKey(created);
    HKEY published = nullptr;
    CHECK(micbridge::platform::windows::PublishTemporaryKeyWithClassForOperation(
        HKEY_CURRENT_USER, temporary, target, marker, endpoint, operation,
        original_class, &published) == ERROR_SUCCESS);
    if (published) RegCloseKey(published);

    marker_rename_status = ERROR_GEN_FAILURE;
    marker_replacement_create_status = ERROR_GEN_FAILURE;
    renamed_marker_path.clear();
    micbridge::platform::windows::SetBeforeBaselineMarkerRemovalHookForTesting(
        ReplaceMarkerPathAfterValidatedOpen);
    const LONG status = micbridge::platform::windows::RemovePublishedBaselineOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, target, marker, endpoint, operation, original_class);
    micbridge::platform::windows::SetBeforeBaselineMarkerRemovalHookForTesting(nullptr);

    CHECK(marker_rename_status == ERROR_SUCCESS);
    CHECK(marker_replacement_create_status == ERROR_SUCCESS);
    CHECK(status == ERROR_SUCCESS);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker)); // same-name replacement must remain untouched
    CHECK(KeyExists(renamed_marker_path) == false); // validated original marker was deleted by handle
    HKEY replacement = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, marker.c_str(), 0,
        KEY_QUERY_VALUE, &replacement) == ERROR_SUCCESS);
    if (replacement) {
        std::wstring owner;
        CHECK(ReadString(replacement, L"Owner", &owner));
        CHECK(owner == L"Foreign");
        RegCloseKey(replacement);
    }
    DeleteTree(base);
}

void TestOrphanMarkerCleanupNeverTouchesPublishedBaselineKey() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring temporary = base +
        L"\\MBAPO-Txn-{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    const std::wstring endpoint =
        L"{0.0.1.12345678}.{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring operation = L"{12345678-1234-1234-1234-123456789ABC}";
    const std::wstring other_operation = L"{87654321-4321-4321-4321-CBA987654321}";
    const std::wstring original_class = L"WindowsOriginalFxClass";
    CHECK(micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarkerForOperationAndClass(
        HKEY_CURRENT_USER, temporary, marker, endpoint, operation,
        original_class, nullptr) == ERROR_SUCCESS);
    CHECK(micbridge::platform::windows::PublishTemporaryKeyWithClassForOperation(
        HKEY_CURRENT_USER, temporary, target, marker, endpoint, operation,
        original_class, nullptr) == ERROR_SUCCESS);
    HKEY target_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
        KEY_SET_VALUE | KEY_QUERY_VALUE, &target_key) == ERROR_SUCCESS);
    const BYTE original_data[] = {0x11, 0x22, 0x33, 0x44};
    if (target_key) {
        CHECK(RegSetValueExW(target_key, L"BaselineSentinel", 0, REG_BINARY,
            original_data, sizeof(original_data)) == ERROR_SUCCESS);
        RegCloseKey(target_key);
    }
    CHECK(micbridge::platform::windows::RemoveOrphanOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, marker, endpoint, other_operation) == ERROR_ACCESS_DENIED);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    CHECK(micbridge::platform::windows::RemoveOrphanOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, marker,
        L"{0.0.1.99999999}.{12345678-1234-1234-1234-123456789ABC}",
        operation) == ERROR_ACCESS_DENIED);
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    CHECK(micbridge::platform::windows::RemoveOrphanOwnershipMarkerForOperation(
        HKEY_CURRENT_USER, marker, endpoint, operation) == ERROR_SUCCESS);
    CHECK(KeyExists(target));
    CHECK(!KeyExists(marker));
    target_key = nullptr;
    CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, target.c_str(), 0,
        KEY_QUERY_VALUE, &target_key) == ERROR_SUCCESS);
    if (target_key) {
        std::wstring observed_class;
        CHECK(ReadKeyClass(target_key, &observed_class));
        CHECK(observed_class == original_class);
        BYTE observed_data[sizeof(original_data)]{};
        DWORD type = 0, bytes = sizeof(observed_data);
        CHECK(RegQueryValueExW(target_key, L"BaselineSentinel", nullptr,
            &type, observed_data, &bytes) == ERROR_SUCCESS);
        CHECK(type == REG_BINARY && bytes == sizeof(original_data));
        for (size_t i = 0; i < sizeof(original_data); ++i)
            CHECK(observed_data[i] == original_data[i]);
        RegCloseKey(target_key);
    }
    DeleteTree(base);
}

void TestBaselineFxKeyIsNeverEligibleForOwnedRecreation() {
    CHECK(!micbridge::platform::windows::MayCreateOwnedFxKeyForAttach(true));
    CHECK(micbridge::platform::windows::MayCreateOwnedFxKeyForAttach(false));
}

void TestBaselineFxKeyDisappearanceRefusesOwnedRecreation() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation = L"stale-operation";
    CHECK(micbridge::platform::windows::CreateOwnedFxKeyForWrite(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-BASELINE-EXISTS}",
        true, &operation) == ERROR_ACCESS_DENIED);
    CHECK(operation.empty());
    CHECK(!KeyExists(target));
    CHECK(!KeyExists(marker));
    DeleteTree(base);
}

void TestBaselineAbsentFxKeyCanBeCreatedWithOwnership() {
    const std::wstring base =
        L"Software\\MicBridgeAPO.OwnershipTxTest\\" + GuidText();
    const std::wstring target = base + L"\\FxProperties";
    const std::wstring marker = base + L"\\Ownership\\Endpoint";
    std::wstring operation;
    CHECK(micbridge::platform::windows::CreateOwnedFxKeyForWrite(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-BASELINE-ABSENT}",
        false, &operation) == ERROR_SUCCESS);
    CHECK(!operation.empty());
    CHECK(KeyExists(target));
    CHECK(KeyExists(marker));
    bool absent = false;
    CHECK(micbridge::platform::windows::RemoveRegistryKeyWithOwnershipMarkerIfEmpty(
        HKEY_CURRENT_USER, target, marker, L"{ENDPOINT-BASELINE-ABSENT}",
        &absent) == ERROR_SUCCESS);
    CHECK(absent);
    CHECK(!KeyExists(target));
    CHECK(!KeyExists(marker));
    DeleteTree(base);
}

void TestInvalidArgumentsDoNotCreateKeys() {
    std::wstring operation;
    const LONG status = micbridge::platform::windows::CreateRegistryKeyWithOwnershipMarker(
        HKEY_CURRENT_USER, L"Software\\MicBridgeAPO.InvalidTarget", L"",
        L"{ENDPOINT}", &operation);
    CHECK(status == ERROR_INVALID_PARAMETER);
    CHECK(!KeyExists(L"Software\\MicBridgeAPO.InvalidTarget"));
}
}

int wmain() {
    TestJournalOperationIdIsUsedForOwnershipClassAndMarker();
    TestPublishUsesValidatedTemporaryHandleWhenItsPathIsReplaced();
    TestPublishNeverOverwritesAnExistingFxPropertiesKey();
    TestTargetAndMarkerAreCreatedTogether();
    TestSameNameReplacementBeforeCommittedHandleOpenIsRejected();
    TestRecreatedTargetWithoutClassIsPreserved();
    TestRecreatedTargetWithDifferentClassIsPreserved();
    TestMissingTargetPreservesOwnershipMarker();
    TestExistingTargetIsNeverClaimed();
    TestExistingMarkerPreventsClaimingTarget();
    TestInvalidArgumentsDoNotCreateKeys();
    TestOwnedEmptyTargetAndMarkerAreDeletedTogether();
    TestUnownedTargetIsNeverDeleted();
    TestOwnershipEndpointMismatchNeverDeletesTarget();
    TestNonEmptyOwnedTargetIsPreserved();
    TestInvalidMarkerSchemaNeverDeletesOwnedTarget();
    TestTamperedOperationMarkerNeverDeletesTarget();
    TestBaselineMarkerRemovalRejectsClassAndOperationMismatch();
    TestBaselineMarkerRemovalUsesValidatedMarkerHandle();
    TestOrphanMarkerCleanupNeverTouchesPublishedBaselineKey();
    TestBaselineFxKeyIsNeverEligibleForOwnedRecreation();
    TestBaselineFxKeyDisappearanceRefusesOwnedRecreation();
    TestBaselineAbsentFxKeyCanBeCreatedWithOwnership();
    if (failures) std::printf("%d registry ownership transaction test(s) failed\n", failures);
    else std::printf("All registry ownership transaction tests passed\n");
    return failures == 0 ? 0 : 1;
}
