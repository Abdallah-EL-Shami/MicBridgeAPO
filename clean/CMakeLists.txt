cmake_minimum_required(VERSION 3.24)
project(MicBridgeAPO_Clean LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

include(CTest)

option(MICBRIDGE_BUILD_WINDOWS_APO "Build the Windows Audio Processing Object" OFF)
option(MICBRIDGE_BUILD_TESTS "Build clean-core tests" ON)

add_library(micbridge_core STATIC
    src/diagnostics/diagnostic_log.cpp
    src/app/application_identity.cpp
    src/app/apo_command_service.cpp
    src/app/apo_verification_service.cpp
    src/device/endpoint_binding_manager.cpp
    src/device/endpoint_baseline_restorer.cpp
    src/device/endpoint_recovery_executor.cpp
    src/device/endpoint_recovery_plan.cpp
    src/device/device_selection_state.cpp
)
target_include_directories(micbridge_core PUBLIC src)

if(WIN32)
    target_sources(micbridge_core PRIVATE
        src/device/capture_endpoint_enumerator.cpp
        src/platform/windows/windows_endpoint_validator.cpp
        src/platform/windows/windows_endpoint_registry.cpp
        src/platform/windows/registry_ownership_transaction.cpp
        src/platform/windows/registry_security_override.cpp
        src/platform/windows/endpoint_baseline_store.cpp
        src/platform/windows/endpoint_operation_journal.cpp
        src/platform/windows/windows_apo_registration.cpp
    )
    target_link_libraries(micbridge_core PUBLIC ole32 propsys uuid advapi32 KtmW32)

    add_executable(MicBridgeClean src/app/micbridge_clean_main.cpp)
    target_include_directories(MicBridgeClean PRIVATE src)
    target_compile_definitions(MicBridgeClean PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_compile_options(MicBridgeClean PRIVATE /W4 /permissive- /EHsc)
    target_link_libraries(MicBridgeClean PRIVATE micbridge_core ole32 advapi32)
    target_compile_definitions(micbridge_core PRIVATE
        $<$<BOOL:${MICBRIDGE_BUILD_TESTS}>:MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS>
    )
endif()

if(MSVC)
    target_compile_options(micbridge_core PRIVATE /W4 /permissive- /EHsc)
else()
    target_compile_options(micbridge_core PRIVATE -Wall -Wextra -Wpedantic)
endif()

if(MICBRIDGE_BUILD_WINDOWS_APO)
    if(NOT WIN32 OR NOT MSVC)
        message(FATAL_ERROR "The Windows APO target requires Windows and MSVC.")
    endif()

    # Keep the portable core unchanged. Windows APOs use the dynamic
    # Universal CRT: /MD for Release and /MDd for Debug.

    set(_mb_kit_roots "$ENV{WindowsSdkDir}" "$ENV{WDKContentRoot}")
    get_filename_component(_mb_program_files_x86
        "$ENV{ProgramFiles}/../Program Files (x86)/Windows Kits/10" ABSOLUTE)
    list(APPEND _mb_kit_roots "${_mb_program_files_x86}")
    set(_mb_baseapo_include_dirs)
    set(_mb_baseapo_library_dirs)
    foreach(_root IN LISTS _mb_kit_roots)
        if(_root AND EXISTS "${_root}")
            file(GLOB _include_versions LIST_DIRECTORIES TRUE "${_root}/Include/*")
            foreach(_version_dir IN LISTS _include_versions)
                list(APPEND _mb_baseapo_include_dirs "${_version_dir}/um")
            endforeach()
            file(GLOB _library_versions LIST_DIRECTORIES TRUE "${_root}/Lib/*")
            foreach(_version_dir IN LISTS _library_versions)
                list(APPEND _mb_baseapo_library_dirs "${_version_dir}/um/x64")
            endforeach()
        endif()
    endforeach()
    find_path(MICBRIDGE_BASEAPO_INCLUDE_DIR NAMES baseaudioprocessingobject.h
        PATHS ${_mb_baseapo_include_dirs} NO_DEFAULT_PATH)
    find_library(MICBRIDGE_BASEAPO_LIBRARY NAMES AudioBaseProcessingObjectV140
        PATHS ${_mb_baseapo_library_dirs} NO_DEFAULT_PATH)
    find_library(MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY NAMES audiomediatypecrt
        PATHS ${_mb_baseapo_library_dirs} NO_DEFAULT_PATH)
    find_library(MICBRIDGE_AUDIOENG_LIBRARY NAMES AudioEng
        PATHS ${_mb_baseapo_library_dirs} NO_DEFAULT_PATH)

    if(NOT MICBRIDGE_BASEAPO_INCLUDE_DIR OR NOT MICBRIDGE_BASEAPO_LIBRARY
       OR NOT MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY OR NOT MICBRIDGE_AUDIOENG_LIBRARY)
        message(FATAL_ERROR
            "The Windows APO requires the WDK baseaudioprocessingobject.h, AudioBaseProcessingObjectV140, audiomediatypecrt, and AudioEng libraries.")
    endif()

    add_library(MicBridgeAPO SHARED
        src/apo/micbridge_apo.cpp
        src/apo/MicBridgeAPO.def
    )
    set_property(TARGET MicBridgeAPO PROPERTY
        MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
    # APO binaries must not contain an embedded application manifest.
    target_link_options(MicBridgeAPO PRIVATE /MANIFEST:NO)
    target_include_directories(MicBridgeAPO PRIVATE
        src/apo ${MICBRIDGE_BASEAPO_INCLUDE_DIR})
    target_compile_definitions(MicBridgeAPO PRIVATE
        UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX
        _WINSOCK_DEPRECATED_NO_WARNINGS)
    target_compile_options(MicBridgeAPO PRIVATE /W4 /permissive- /EHsc)
    target_link_libraries(MicBridgeAPO PRIVATE
        ws2_32 ole32 iphlpapi
        ${MICBRIDGE_BASEAPO_LIBRARY}
        ${MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY}
        ${MICBRIDGE_AUDIOENG_LIBRARY}
        oleaut32 advapi32 user32 uuid)
    if(MICBRIDGE_BUILD_TESTS)
        add_executable(micbridge_windows_apo_com_smoke
            tests/windows_apo_com_smoke.cpp)
        target_include_directories(micbridge_windows_apo_com_smoke PRIVATE src/apo)
        target_compile_definitions(micbridge_windows_apo_com_smoke PRIVATE
            UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
        target_compile_options(micbridge_windows_apo_com_smoke PRIVATE /W4 /permissive- /EHsc)
        target_link_libraries(micbridge_windows_apo_com_smoke PRIVATE ole32)
        add_test(NAME micbridge_windows_apo_com_smoke
            COMMAND micbridge_windows_apo_com_smoke $<TARGET_FILE:MicBridgeAPO>)
    endif()
endif()


if(MICBRIDGE_BUILD_TESTS)
    add_executable(micbridge_apo_command_service_tests tests/apo_command_service_tests.cpp)
    target_include_directories(micbridge_apo_command_service_tests PRIVATE src)
    target_link_libraries(micbridge_apo_command_service_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_apo_command_service_tests COMMAND micbridge_apo_command_service_tests)

    add_executable(micbridge_apo_verification_service_tests tests/apo_verification_service_tests.cpp)
    target_include_directories(micbridge_apo_verification_service_tests PRIVATE src)
    target_link_libraries(micbridge_apo_verification_service_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_apo_verification_service_tests COMMAND micbridge_apo_verification_service_tests)

    add_executable(micbridge_clean_core_tests tests/core_tests.cpp)
    target_include_directories(micbridge_clean_core_tests PRIVATE src)
    target_link_libraries(micbridge_clean_core_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_clean_core_tests COMMAND micbridge_clean_core_tests)

    add_executable(micbridge_endpoint_recovery_plan_tests
        tests/endpoint_recovery_plan_tests.cpp
    )
    target_include_directories(micbridge_endpoint_recovery_plan_tests PRIVATE src)
    target_link_libraries(micbridge_endpoint_recovery_plan_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_endpoint_recovery_plan_tests
        COMMAND micbridge_endpoint_recovery_plan_tests)

    add_executable(micbridge_endpoint_binding_tests tests/endpoint_binding_tests.cpp)
    target_include_directories(micbridge_endpoint_binding_tests PRIVATE src)
    target_link_libraries(micbridge_endpoint_binding_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_endpoint_binding_tests COMMAND micbridge_endpoint_binding_tests)

    add_executable(micbridge_device_selection_state_tests tests/device_selection_state_tests.cpp)
    target_include_directories(micbridge_device_selection_state_tests PRIVATE src)
    target_link_libraries(micbridge_device_selection_state_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_device_selection_state_tests COMMAND micbridge_device_selection_state_tests)

    if(WIN32)
        add_executable(micbridge_udp_broadcast_share_smoke
            tests/udp_broadcast_share_smoke.cpp
        )
        target_link_libraries(micbridge_udp_broadcast_share_smoke PRIVATE ws2_32)
        add_test(NAME micbridge_udp_broadcast_share_smoke
            COMMAND micbridge_udp_broadcast_share_smoke)

        add_executable(micbridge_windows_audio_format_smoke
            tests/windows_audio_format_smoke.cpp
        )
        target_include_directories(micbridge_windows_audio_format_smoke PRIVATE src)
        add_test(NAME micbridge_windows_audio_format_smoke
            COMMAND micbridge_windows_audio_format_smoke)

        add_executable(micbridge_windows_capture_endpoint_smoke
            tests/windows_capture_endpoint_smoke.cpp
        )
        target_include_directories(micbridge_windows_capture_endpoint_smoke PRIVATE src)
        target_link_libraries(micbridge_windows_capture_endpoint_smoke PRIVATE micbridge_core)
        add_test(NAME micbridge_windows_capture_endpoint_smoke
            COMMAND micbridge_windows_capture_endpoint_smoke)

        add_executable(micbridge_windows_registry_ownership_transaction_tests
            tests/windows_registry_ownership_transaction_tests.cpp)
        target_include_directories(micbridge_windows_registry_ownership_transaction_tests PRIVATE src)
        target_compile_definitions(micbridge_windows_registry_ownership_transaction_tests PRIVATE
            UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX
            MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
        target_compile_options(micbridge_windows_registry_ownership_transaction_tests PRIVATE /W4 /permissive- /EHsc)
        target_link_libraries(micbridge_windows_registry_ownership_transaction_tests PRIVATE micbridge_core KtmW32)
        add_test(NAME micbridge_windows_registry_ownership_transaction_tests
            COMMAND micbridge_windows_registry_ownership_transaction_tests)

        add_executable(micbridge_registry_security_override_tests
            tests/registry_security_override_tests.cpp)
        target_include_directories(micbridge_registry_security_override_tests PRIVATE src)
        target_compile_definitions(micbridge_registry_security_override_tests PRIVATE
            MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
        target_link_libraries(micbridge_registry_security_override_tests PRIVATE micbridge_core advapi32)
        add_test(NAME micbridge_registry_security_override_tests
            COMMAND micbridge_registry_security_override_tests)

        add_executable(micbridge_windows_endpoint_registry_tests
            tests/windows_endpoint_registry_tests.cpp)
        target_include_directories(micbridge_windows_endpoint_registry_tests PRIVATE src)
        target_compile_definitions(micbridge_windows_endpoint_registry_tests PRIVATE
            UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX
            MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
        target_compile_options(micbridge_windows_endpoint_registry_tests PRIVATE
            /W4 /permissive- /EHsc)
        target_link_libraries(micbridge_windows_endpoint_registry_tests PRIVATE
            micbridge_core advapi32)
        add_test(NAME micbridge_windows_endpoint_registry_tests
            COMMAND micbridge_windows_endpoint_registry_tests)

        add_executable(micbridge_win10_registry_acl_inheritance_test
            tests/win10_registry_acl_inheritance_test.cpp)
        target_compile_definitions(micbridge_win10_registry_acl_inheritance_test PRIVATE
            UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
        target_compile_options(micbridge_win10_registry_acl_inheritance_test PRIVATE
            /W4 /permissive- /EHsc)
        target_link_libraries(micbridge_win10_registry_acl_inheritance_test PRIVATE advapi32)
        # Explicit Windows 10 validation executable; intentionally not registered with CTest.
        add_executable(micbridge_endpoint_baseline_store_tests
            tests/endpoint_baseline_store_tests.cpp
        )
        target_include_directories(micbridge_endpoint_baseline_store_tests PRIVATE src)
        target_link_libraries(micbridge_endpoint_baseline_store_tests PRIVATE micbridge_core)
        add_test(NAME micbridge_endpoint_baseline_store_tests
            COMMAND micbridge_endpoint_baseline_store_tests)

        add_executable(micbridge_endpoint_operation_journal_tests
            tests/endpoint_operation_journal_tests.cpp
        )
        target_include_directories(micbridge_endpoint_operation_journal_tests PRIVATE src)
        target_link_libraries(micbridge_endpoint_operation_journal_tests PRIVATE micbridge_core)
        add_test(NAME micbridge_endpoint_operation_journal_tests
            COMMAND micbridge_endpoint_operation_journal_tests)

        add_executable(micbridge_windows_apo_registration_tests
            tests/windows_apo_registration_tests.cpp
        )
        target_include_directories(micbridge_windows_apo_registration_tests PRIVATE src)
        target_compile_definitions(micbridge_windows_apo_registration_tests PRIVATE
            MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS)
        target_link_libraries(micbridge_windows_apo_registration_tests PRIVATE micbridge_core advapi32)
        add_test(NAME micbridge_windows_apo_registration_tests
            COMMAND micbridge_windows_apo_registration_tests)
    endif()
endif()
