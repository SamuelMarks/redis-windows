#[=======================================================================[.rst:
redis-windows
-------------

Zero-patch, 100% out-of-tree CMake build system for native Windows (MSVC) and
POSIX host builds of upstream Redis.

Configures directly against a pristine, read-only ``${REDIS_SOURCE_DIR}``
checkout (or ``FetchContent`` fallback), lowers C99/C11/GNU constructs out of
tree via ``auto_win_msvc_transform_sources`` (``cdd-c-transform``), links
``auto-win-msvc`` on MSVC/Windows, enforces ``/STACK:8388608`` (8 MB stack) on
MSVC targets, and runs out-of-tree functional, Tcl, and upstream-immutability
CTests.
#]=======================================================================]

cmake_minimum_required(VERSION 3.24)
cmake_policy(SET CMP0135 NEW)
if(POLICY CMP0091)
    cmake_policy(SET CMP0091 NEW)
    set(CMAKE_POLICY_DEFAULT_CMP0091 NEW)
endif()

if(DEFINED ENV{GIT_CONFIG_COUNT})
    unset(ENV{GIT_CONFIG_COUNT})
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Windows" AND CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(CMAKE_OSX_ARCHITECTURES "")
    set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
endif()

list(APPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")

# Resolve local sibling auto-win-msvc automatically when present
if(NOT DEFINED FETCHCONTENT_SOURCE_DIR_AUTO_WIN_MSVC
   AND NOT DEFINED FETCHCONTENT_SOURCE_DIR_AUTO-WIN-MSVC
   AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../auto-win-msvc/CMakeLists.txt")
    get_filename_component(_local_awm_dir "${CMAKE_CURRENT_SOURCE_DIR}/../auto-win-msvc" ABSOLUTE)
    set(FETCHCONTENT_SOURCE_DIR_AUTO_WIN_MSVC "${_local_awm_dir}" CACHE PATH "Local sibling auto-win-msvc source directory" FORCE)
endif()

# Resolve upstream Redis source tree (never modified at configure, build, or test time)
set(REDIS_UPSTREAM_GIT_TAG "f12f2a1e0f9ac47c1bbd356a95ac49b59d28012e" CACHE STRING "Certified upstream Redis git commit or tag")
if(NOT DEFINED REDIS_SOURCE_DIR OR "${REDIS_SOURCE_DIR}" STREQUAL "")
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../redis/src/server.c")
        get_filename_component(_default_redis_dir "${CMAKE_CURRENT_SOURCE_DIR}/../redis" ABSOLUTE)
        set(REDIS_SOURCE_DIR "${_default_redis_dir}" CACHE PATH "Path to pristine upstream Redis source tree")
    endif()
endif()

include(FetchContent)

if(NOT DEFINED REDIS_SOURCE_DIR OR "${REDIS_SOURCE_DIR}" STREQUAL "")
    FetchContent_Declare(
        redis_upstream
        GIT_REPOSITORY https://github.com/redis/redis.git
        GIT_TAG        ${REDIS_UPSTREAM_GIT_TAG}
        GIT_SUBMODULES ""
    )
    FetchContent_Populate(redis_upstream)
    set(REDIS_SOURCE_DIR "${redis_upstream_SOURCE_DIR}" CACHE PATH "Path to pristine upstream Redis source tree" FORCE)
endif()

get_filename_component(REDIS_SOURCE_DIR "${REDIS_SOURCE_DIR}" ABSOLUTE)
if(NOT EXISTS "${REDIS_SOURCE_DIR}/src/server.c")
    message(FATAL_ERROR "REDIS_SOURCE_DIR ('${REDIS_SOURCE_DIR}') does not contain src/server.c")
endif()

include(Utils)
redis_parse_version("${REDIS_SOURCE_DIR}" REDIS_VERSION_MAJOR REDIS_VERSION_MINOR REDIS_VERSION_PATCH)

project(redis-windows
    VERSION "${REDIS_VERSION_MAJOR}.${REDIS_VERSION_MINOR}.${REDIS_VERSION_PATCH}"
    LANGUAGES C
)

include(GNUInstallDirs)
include(CTest)

option(BUILD_LUA "Build Redis Lua scripting engine" ON)
option(BUILD_VECTOR_SETS "Build built-in Redis Vector Sets module" ON)
option(BUILD_TEST_MODULES "Build Redis dynamic test modules" ON)
option(BUILD_EXAMPLE_MODULES "Build Redis example modules" OFF)
set(BUILD_TLS "OFF" CACHE STRING "Build Redis with OpenSSL TLS support (OFF, ON, or module)")

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")

# Bring in certified auto-win-msvc (provides POSIX compatibility library on Windows/MSVC
# and auto_win_msvc_transform_sources CST lowering across all toolchains).
set(AUTO_WIN_MSVC_BUILD_TESTING OFF CACHE BOOL "Disable internal auto-win-msvc unit tests in downstream build" FORCE)
FetchContent_Declare(
    auto_win_msvc
    GIT_REPOSITORY https://github.com/SamuelMarks/auto-win-msvc.git
    GIT_TAG        7c663269c7d511fc4a0f3e33bd6a20d6fde66a55
    GIT_SUBMODULES ""
)
FetchContent_MakeAvailable(auto_win_msvc)

if(NOT COMMAND auto_win_msvc_transform_sources)
    include("${auto_win_msvc_SOURCE_DIR}/cmake/AutoWinMsvcTransform.cmake")
endif()

if(MSVC AND NOT CMAKE_HOST_WIN32)
    set(CMAKE_MSVC_DEBUG_INFORMATION_FORMAT "Embedded")
    if(NOT CMAKE_NM)
        find_program(_REDIS_WIN_HOST_NM
            NAMES llvm-nm x86_64-w64-mingw32-nm nm
            PATHS /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin
        )
        if(_REDIS_WIN_HOST_NM)
            set(CMAKE_NM "${_REDIS_WIN_HOST_NM}" CACHE FILEPATH "Host nm tool for WINDOWS_EXPORT_ALL_SYMBOLS" FORCE)
        endif()
    endif()
    set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} /MANIFEST:NO /INCREMENTAL:NO")
    set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} /MANIFEST:NO /INCREMENTAL:NO")
endif()

redis_parse_build_option("${BUILD_TLS}" USE_TLS)
if(USE_TLS EQUAL 1)
    find_package(OpenSSL REQUIRED)
endif()

set(REDIS_TRANSFORM_DIR "${CMAKE_BINARY_DIR}/transformed")
set(REDIS_GENERATED_INC_DIR "${CMAKE_BINARY_DIR}/generated_include")
redis_generate_release_header("${REDIS_SOURCE_DIR}" "${REDIS_GENERATED_INC_DIR}")

include(SourceFiles)
include(RedisDeps)
include(RedisTargets)
include(Packaging)

redis_add_bundled_dependencies("${REDIS_SOURCE_DIR}" "${REDIS_TRANSFORM_DIR}")
redis_add_core_and_module_targets("${REDIS_SOURCE_DIR}" "${REDIS_TRANSFORM_DIR}" "${REDIS_GENERATED_INC_DIR}")
redis_configure_packaging("${REDIS_SOURCE_DIR}" "${REDIS_VERSION_MAJOR}" "${REDIS_VERSION_MINOR}" "${REDIS_VERSION_PATCH}")

include(CPack)

if(BUILD_TESTING)
    include(RedisTests)
    redis_register_ctests("${REDIS_SOURCE_DIR}" "${CMAKE_CURRENT_SOURCE_DIR}")
endif()
