cmake_minimum_required(VERSION 3.24)
project(MicBridgeAPO_Clean LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

include(CTest)

option(MICBRIDGE_BUILD_WINDOWS_APO "Build the Windows Audio Processing Object" OFF)
option(MICBRIDGE_BUILD_TESTS "Build clean-core tests" ON)

add_library(micbridge_core STATIC
    src/app/application_identity.cpp
    src/device/endpoint_binding_manager.cpp
    src/device/device_selection_state.cpp
)
target_include_directories(micbridge_core PUBLIC src)

if(WIN32)
    target_sources(micbridge_core PRIVATE
        src/device/capture_endpoint_enumerator.cpp
        src/platform/windows/windows_endpoint_validator.cpp
        src/platform/windows/windows_endpoint_registry.cpp
        src/platform/windows/endpoint_baseline_store.cpp
    )
    target_link_libraries(micbridge_core PUBLIC ole32 propsys uuid advapi32)
endif()

if(MSVC)
    target_compile_options(micbridge_core PRIVATE /W4 /permissive- /EHsc)
else()
    target_compile_options(micbridge_core PRIVATE -Wall -Wextra -Wpedantic)
endif()

if(MICBRIDGE_BUILD_WINDOWS_APO)
    if(NOT WIN32 OR NOT MSVC)
        message(FATAL_ERROR "The APO target requires Windows and MSVC.")
    endif()
    message(FATAL_ERROR "APO sources are intentionally not ported yet. Enable this only after the WDK dependency and deployment contract are implemented.")
endif()

if(MICBRIDGE_BUILD_TESTS)
    add_executable(micbridge_clean_core_tests tests/core_tests.cpp)
    target_include_directories(micbridge_clean_core_tests PRIVATE src)
    target_link_libraries(micbridge_clean_core_tests PRIVATE micbridge_core)
    add_test(NAME micbridge_clean_core_tests COMMAND micbridge_clean_core_tests)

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
    endif()
endif()
