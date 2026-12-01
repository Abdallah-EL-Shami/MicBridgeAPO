cmake_minimum_required(VERSION 3.20)
project(MicBridgeAPO LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

include(CTest)
option(MICBRIDGE_BUILD_APO "Build the Windows Audio Processing Object DLL" ON)

if(MICBRIDGE_BUILD_APO)
    if(NOT WIN32)
        message(FATAL_ERROR "MicBridgeAPO is Windows-only. Use -DMICBRIDGE_BUILD_APO=OFF to build portable core tests.")
    endif()

    # Static CRT keeps audiodg.exe independent of a separately installed VC runtime.
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

    add_library(MicBridgeAPO SHARED
        src/MicBridgeAPO.cpp
        src/MicBridgeAPO.def
    )
    target_compile_definitions(MicBridgeAPO PRIVATE
        UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX
        _WINSOCK_DEPRECATED_NO_WARNINGS
    )
    target_compile_options(MicBridgeAPO PRIVATE /W4 /permissive- /EHsc)
    target_link_libraries(MicBridgeAPO PRIVATE ws2_32 ole32 iphlpapi)

    # Resolve the required WDK CBaseAudioProcessingObject implementation.
    # The header alone is insufficient; production links the implementation below.
    get_filename_component(_mb_program_files_x86
        "$ENV{ProgramFiles}/../Program Files (x86)/Windows Kits/10" ABSOLUTE)
    set(_mb_kit_roots
        "$ENV{WindowsSdkDir}"
        "$ENV{WDKContentRoot}"
        "${_mb_program_files_x86}"
    )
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
    find_path(MICBRIDGE_BASEAPO_INCLUDE_DIR
        NAMES baseaudioprocessingobject.h
        PATHS ${_mb_baseapo_include_dirs}
        NO_DEFAULT_PATH
    )
    find_library(MICBRIDGE_BASEAPO_LIBRARY
        NAMES AudioBaseProcessingObjectV140
        PATHS ${_mb_baseapo_library_dirs}
        NO_DEFAULT_PATH
    )
    find_library(MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY
        NAMES audiomediatypecrt
        PATHS ${_mb_baseapo_library_dirs}
        NO_DEFAULT_PATH
    )
    find_library(MICBRIDGE_AUDIOENG_LIBRARY
        NAMES AudioEng
        PATHS ${_mb_baseapo_library_dirs}
        NO_DEFAULT_PATH
    )
    if(MICBRIDGE_BASEAPO_INCLUDE_DIR AND MICBRIDGE_BASEAPO_LIBRARY
       AND MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY AND MICBRIDGE_AUDIOENG_LIBRARY)
        target_include_directories(MicBridgeAPO PRIVATE
            ${MICBRIDGE_BASEAPO_INCLUDE_DIR})
        target_link_libraries(MicBridgeAPO PRIVATE
            ${MICBRIDGE_BASEAPO_LIBRARY}
            ${MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY}
            ${MICBRIDGE_AUDIOENG_LIBRARY}
            ole32 oleaut32 advapi32 user32 uuid)
        add_executable(micbridge_cbase_link_probe tests/cbase_link_probe.cpp)
        target_include_directories(micbridge_cbase_link_probe PRIVATE
            ${MICBRIDGE_BASEAPO_INCLUDE_DIR})
        target_compile_options(micbridge_cbase_link_probe PRIVATE /W4 /permissive- /EHsc)
        target_compile_definitions(micbridge_cbase_link_probe PRIVATE
            UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
        target_link_libraries(micbridge_cbase_link_probe PRIVATE
            ${MICBRIDGE_BASEAPO_LIBRARY}
            ${MICBRIDGE_AUDIOMEDIATYPECRT_LIBRARY}
            ${MICBRIDGE_AUDIOENG_LIBRARY}
            ole32 oleaut32 advapi32 user32 uuid)
        add_test(NAME micbridge_cbase_constructor_destructor_link
            COMMAND micbridge_cbase_link_probe)
        message(STATUS "CBaseAudioProcessingObject link probe ENABLED")
    else()
        message(FATAL_ERROR
            "CBaseAudioProcessingObject is now required by MicBridgeAPO, but the WDK header or AudioBaseProcessingObjectV140/audiomediatypecrt/AudioEng libraries were not found")
    endif()
endif()

if(WIN32)
    # This bootstrap is intentionally non-operational until its independent
    # signature, manifest, file-handle, and handoff checks are implemented.
    add_executable(MicBridgeBootstrap
        src/MicBridgeBootstrap.cpp
        src/MicBridgeBootstrapTrust.cpp
    )
    target_compile_options(MicBridgeBootstrap PRIVATE /W4 /permissive- /EHsc)
    target_compile_definitions(MicBridgeBootstrap PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_link_libraries(MicBridgeBootstrap PRIVATE wintrust crypt32 bcrypt)

    if(BUILD_TESTING)
        add_executable(micbridge_bootstrap_signature_test
            tests/bootstrap_signature_rejects_unsigned.cpp
            src/MicBridgeBootstrapTrust.cpp
        )
        target_include_directories(micbridge_bootstrap_signature_test PRIVATE src)
        target_compile_options(micbridge_bootstrap_signature_test PRIVATE /W4 /permissive- /EHsc)
        target_compile_definitions(micbridge_bootstrap_signature_test PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
        target_compile_definitions(micbridge_bootstrap_signature_test PRIVATE MICBRIDGE_BOOTSTRAP_TESTING)
        target_link_libraries(micbridge_bootstrap_signature_test PRIVATE wintrust crypt32 bcrypt)
        add_test(NAME micbridge_bootstrap_rejects_unsigned
            COMMAND micbridge_bootstrap_signature_test $<TARGET_FILE:micbridge_bootstrap_fail_closed>)
    endif()
endif()

if(BUILD_TESTING)
    add_executable(micbridge_core_tests tests/core_tests.cpp)
    target_include_directories(micbridge_core_tests PRIVATE src)
    if(MSVC)
        target_compile_options(micbridge_core_tests PRIVATE /W4 /permissive- /EHsc)
    else()
        target_compile_options(micbridge_core_tests PRIVATE -Wall -Wextra -Wpedantic)
    endif()
    add_test(NAME micbridge_core_tests COMMAND micbridge_core_tests)

    if(WIN32)
        add_executable(micbridge_bootstrap_fail_closed tests/bootstrap_fail_closed.cpp)
        target_compile_options(micbridge_bootstrap_fail_closed PRIVATE /W4 /permissive- /EHsc)
        add_test(NAME micbridge_bootstrap_fail_closed
            COMMAND micbridge_bootstrap_fail_closed $<TARGET_FILE:MicBridgeBootstrap>)
    endif()

    if(WIN32)
        add_executable(micbridge_udp_broadcast_share_smoke tests/udp_broadcast_share_smoke.cpp)
        target_compile_options(micbridge_udp_broadcast_share_smoke PRIVATE /W4 /permissive- /EHsc)
        target_link_libraries(micbridge_udp_broadcast_share_smoke PRIVATE ws2_32)
        add_test(NAME micbridge_udp_broadcast_share_smoke COMMAND micbridge_udp_broadcast_share_smoke)
    endif()

    if(WIN32 AND MICBRIDGE_BUILD_APO)
        add_executable(micbridge_apo_com_smoke tests/apo_com_smoke.cpp)
        target_compile_options(micbridge_apo_com_smoke PRIVATE /W4 /permissive- /EHsc)
        target_link_libraries(micbridge_apo_com_smoke PRIVATE ole32)
        add_test(NAME micbridge_apo_com_smoke
            COMMAND micbridge_apo_com_smoke $<TARGET_FILE:MicBridgeAPO>)
    endif()
endif()
