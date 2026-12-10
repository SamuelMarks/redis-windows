#[=======================================================================[.rst:
RedisTargets
------------

Out-of-tree target construction for ``redis-server``, ``redis-cli``,
``redis-benchmark``, companion binaries (``redis-sentinel``,
``redis-check-rdb``, ``redis-check-aof``), example modules, and dynamic test
modules (``.dll`` on Windows/MSVC, ``.so``/``.dylib`` on Unix).

Routes all pristine C sources and local headers through
``auto_win_msvc_transform_sources`` and configures ``/STACK:8388608`` (8 MB
stack reserve) on MSVC targets.
#]=======================================================================]

include_guard(GLOBAL)

#[=======================================================================[.rst:
.. command:: redis_apply_common_target_flags

  Applies platform compile flags, ``/STACK:8388608`` MSVC linker stack size,
  and ``auto-win-msvc`` / POSIX system libraries to a Redis executable or
  module target::

    redis_apply_common_target_flags(<target> <is_executable>)
#]=======================================================================]
function(redis_apply_common_target_flags TARGET_NAME IS_EXECUTABLE)
    target_compile_definitions(${TARGET_NAME} PRIVATE REDIS_STATIC=)
    if(MSVC)
        target_compile_options(${TARGET_NAME} PRIVATE
            /std:c11
            /experimental:c11atomics
            /FIauto-win-msvc-configure.h
            /W3
        )
        target_compile_definitions(${TARGET_NAME} PRIVATE
            _CRT_SECURE_NO_WARNINGS
            _CRT_NONSTDC_NO_DEPRECATE
            _CRT_NONSTDC_NO_WARNINGS
            _WINSOCK_DEPRECATED_NO_WARNINGS
            WIN32_LEAN_AND_MEAN
            NOMINMAX
            _USE_MATH_DEFINES
            _ENABLE_ATOMIC_ALIGNMENT_FIX
            LITTLE_ENDIAN=1234
            BIG_ENDIAN=4321
            BYTE_ORDER=1234
            UNALIGNED_LE_CPU=1
            HAVE_EPOLL=1
            HAVE_PIPE2=1
            AF_LOCAL=1
            SI_USER=0
            ESOCKTNOSUPPORT=10044
            EPFNOSUPPORT=10047
        )
        target_link_options(${TARGET_NAME} PRIVATE /STACK:8388608 /OPT:NOICF)
        if((MSVC OR WIN32) AND TARGET auto-win-msvc)
            target_link_libraries(${TARGET_NAME} PRIVATE auto-win-msvc)
        endif()
    else()
        if(APPLE)
            if(IS_EXECUTABLE)
                target_link_options(${TARGET_NAME} PRIVATE -rdynamic)
                target_link_libraries(${TARGET_NAME} PRIVATE dl m pthread)
            else()
                target_link_options(${TARGET_NAME} PRIVATE -undefined dynamic_lookup)
            endif()
        elseif(UNIX)
            if(IS_EXECUTABLE)
                target_link_options(${TARGET_NAME} PRIVATE -rdynamic)
                target_link_libraries(${TARGET_NAME} PRIVATE dl m pthread)
                if(CMAKE_SYSTEM_NAME MATCHES "^.*BSD$|DragonFly")
                    target_compile_definitions(${TARGET_NAME} PRIVATE USE_BACKTRACE)
                    target_link_libraries(${TARGET_NAME} PRIVATE execinfo)
                endif()
            endif()
        endif()
    endif()
endfunction()

#[=======================================================================[.rst:
.. command:: redis_create_companion_binary

  Creates a post-build companion executable alias (``redis-sentinel``,
  ``redis-check-rdb``, ``redis-check-aof``) next to ``redis-server`` via copy
  on Windows and symlink on Unix::

    redis_create_companion_binary(<source_target> <alias_name>)
#]=======================================================================]
function(redis_create_companion_binary SOURCE_TARGET ALIAS_NAME)
    if(WIN32)
        add_custom_command(
            TARGET ${SOURCE_TARGET} POST_BUILD
            COMMAND "${CMAKE_COMMAND}" -E copy_if_different
                "$<TARGET_FILE:${SOURCE_TARGET}>"
                "$<TARGET_FILE_DIR:${SOURCE_TARGET}>/${ALIAS_NAME}${CMAKE_EXECUTABLE_SUFFIX}"
            VERBATIM
        )
    else()
        add_custom_command(
            TARGET ${SOURCE_TARGET} POST_BUILD
            COMMAND "${CMAKE_COMMAND}" -E create_symlink
                "$<TARGET_FILE_NAME:${SOURCE_TARGET}>"
                "$<TARGET_FILE_DIR:${SOURCE_TARGET}>/${ALIAS_NAME}${CMAKE_EXECUTABLE_SUFFIX}"
            VERBATIM
        )
    endif()
endfunction()

#[=======================================================================[.rst:
.. command:: redis_map_raw_to_transformed

  Maps a list of pristine ``<source_dir>/...`` paths to their corresponding
  out-of-tree ``<transform_dir>/...`` paths produced by
  ``auto_win_msvc_transform_sources``::

    redis_map_raw_to_transformed(<source_dir> <transform_dir> <in_list> <out_var>)
#]=======================================================================]
function(redis_map_raw_to_transformed SOURCE_DIR TRANSFORM_DIR IN_LIST OUT_VAR)
    set(_mapped "")
    foreach(_raw IN LISTS IN_LIST)
        file(RELATIVE_PATH _rel "${SOURCE_DIR}" "${_raw}")
        list(APPEND _mapped "${TRANSFORM_DIR}/${_rel}")
    endforeach()
    set(${OUT_VAR} "${_mapped}" PARENT_SCOPE)
endfunction()

#[=======================================================================[.rst:
.. command:: redis_add_core_and_module_targets

  Transforms all Redis server/CLI/benchmark/vector-set/module C sources out of
  tree and defines the executable and shared-module targets::

    redis_add_core_and_module_targets(<source_dir> <transform_dir> <gen_inc_dir>)
#]=======================================================================]
function(redis_add_core_and_module_targets SOURCE_DIR TRANSFORM_DIR GEN_INC_DIR)
    redis_collect_source_lists("${SOURCE_DIR}")

    set(_awm_inc "")
    if(DEFINED auto_win_msvc_SOURCE_DIR AND EXISTS "${auto_win_msvc_SOURCE_DIR}/include")
        list(APPEND _awm_inc "${auto_win_msvc_SOURCE_DIR}/include")
    endif()
    if(EXISTS "${CMAKE_BINARY_DIR}/posix_includes")
        list(APPEND _awm_inc "${CMAKE_BINARY_DIR}/posix_includes")
    endif()

    set(_core_inc_dirs
        "${SOURCE_DIR}/src"
        "${SOURCE_DIR}/modules/vector-sets"
        "${SOURCE_DIR}/deps/linenoise"
        "${SOURCE_DIR}/deps/lua/src"
        "${SOURCE_DIR}/deps/hdr_histogram"
        "${SOURCE_DIR}/deps/fpconv"
        "${SOURCE_DIR}/deps/xxhash"
        ${_awm_inc}
    )

    auto_win_msvc_transform_sources(
        SOURCES ${REDIS_ALL_CORE_RAW_SRCS}
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _unused_all_core_gen
        INCLUDE_DIRS ${_core_inc_dirs}
    )

    set(_server_raw_all ${REDIS_SERVER_RAW_SRCS} ${REDIS_VEC_SETS_RAW_SRCS})
    redis_map_raw_to_transformed("${SOURCE_DIR}" "${TRANSFORM_DIR}" "${_server_raw_all}" _server_gen_srcs)
    redis_map_raw_to_transformed("${SOURCE_DIR}" "${TRANSFORM_DIR}" "${REDIS_CLI_RAW_SRCS}" _cli_gen_srcs)
    redis_map_raw_to_transformed("${SOURCE_DIR}" "${TRANSFORM_DIR}" "${REDIS_BENCHMARK_RAW_SRCS}" _bench_gen_srcs)

    set(_target_inc_dirs
        "${TRANSFORM_DIR}/src"
        "${GEN_INC_DIR}"
        "${TRANSFORM_DIR}/modules/vector-sets"
        "${TRANSFORM_DIR}/deps/hiredis"
        "${TRANSFORM_DIR}/deps/linenoise"
        "${TRANSFORM_DIR}/deps/lua/src"
        "${TRANSFORM_DIR}/deps/hdr_histogram"
        "${TRANSFORM_DIR}/deps/fpconv"
        "${TRANSFORM_DIR}/deps/xxhash"
    )

    # 1. redis-server (plus companion binaries redis-sentinel, redis-check-rdb, redis-check-aof)
    add_executable(redis-server ${_server_gen_srcs})
    target_include_directories(redis-server BEFORE PRIVATE ${_target_inc_dirs})
    target_compile_definitions(redis-server PRIVATE REDIS_TEST)
    if(BUILD_VECTOR_SETS AND REDIS_VEC_SETS_RAW_SRCS)
        target_compile_definitions(redis-server PRIVATE INCLUDE_VEC_SETS=1)
    endif()
    if(BUILD_LUA)
        target_compile_definitions(redis-server PRIVATE LUA_ENABLED)
    endif()
    target_link_libraries(redis-server PRIVATE
        hiredis::hiredis
        lualib
        hdr_histogram
        fpconv
        xxhash
        tre
    )
    if(USE_TLS)
        target_compile_definitions(redis-server PRIVATE USE_OPENSSL=1 BUILD_TLS_MODULE=0)
        target_link_libraries(redis-server PRIVATE OpenSSL::SSL OpenSSL::Crypto)
    endif()
    redis_apply_common_target_flags(redis-server TRUE)

    redis_create_companion_binary(redis-server redis-sentinel)
    redis_create_companion_binary(redis-server redis-check-rdb)
    redis_create_companion_binary(redis-server redis-check-aof)

    install(TARGETS redis-server
        RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}"
        COMPONENT "redis"
    )
    install(FILES
        "$<TARGET_FILE_DIR:redis-server>/redis-sentinel${CMAKE_EXECUTABLE_SUFFIX}"
        "$<TARGET_FILE_DIR:redis-server>/redis-check-rdb${CMAKE_EXECUTABLE_SUFFIX}"
        "$<TARGET_FILE_DIR:redis-server>/redis-check-aof${CMAKE_EXECUTABLE_SUFFIX}"
        DESTINATION "${CMAKE_INSTALL_BINDIR}"
        COMPONENT "redis"
    )

    set(_cli_target_inc_dirs
        "${TRANSFORM_DIR}/deps/hiredis"
        "${TRANSFORM_DIR}/src"
        "${GEN_INC_DIR}"
        "${TRANSFORM_DIR}/deps/lua/src"
        "${TRANSFORM_DIR}/deps/linenoise"
        "${TRANSFORM_DIR}/deps/hdr_histogram"
        "${TRANSFORM_DIR}/deps/fpconv"
        "${TRANSFORM_DIR}/deps/xxhash"
    )

    # 2. redis-cli
    add_executable(redis-cli ${_cli_gen_srcs})
    target_include_directories(redis-cli BEFORE PRIVATE ${_cli_target_inc_dirs})
    target_link_libraries(redis-cli PRIVATE
        hiredis::hiredis
        linenoise
        hdr_histogram
        fpconv
        xxhash
    )
    if(USE_TLS)
        target_compile_definitions(redis-cli PRIVATE USE_OPENSSL=1)
        target_link_libraries(redis-cli PRIVATE OpenSSL::SSL OpenSSL::Crypto)
    endif()
    redis_apply_common_target_flags(redis-cli TRUE)
    install(TARGETS redis-cli
        RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}"
        COMPONENT "redis"
    )

    # 3. redis-benchmark
    add_executable(redis-benchmark ${_bench_gen_srcs})
    target_include_directories(redis-benchmark BEFORE PRIVATE ${_cli_target_inc_dirs})
    target_link_libraries(redis-benchmark PRIVATE
        hiredis::hiredis
        hdr_histogram
        fpconv
        xxhash
    )
    if(USE_TLS)
        target_compile_definitions(redis-benchmark PRIVATE USE_OPENSSL=1)
        target_link_libraries(redis-benchmark PRIVATE OpenSSL::SSL OpenSSL::Crypto)
    endif()
    redis_apply_common_target_flags(redis-benchmark TRUE)
    install(TARGETS redis-benchmark
        RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}"
        COMPONENT "redis"
    )

    # 4. Optional example modules (src/modules/*.c)
    if(BUILD_EXAMPLE_MODULES AND REDIS_EXAMPLE_MODULE_NAMES)
        set(_example_raw_srcs "")
        foreach(_mname IN LISTS REDIS_EXAMPLE_MODULE_NAMES)
            list(APPEND _example_raw_srcs "${SOURCE_DIR}/src/modules/${_mname}.c")
        endforeach()
        auto_win_msvc_transform_sources(
            SOURCES ${_example_raw_srcs}
            SOURCE_ROOT "${SOURCE_DIR}"
            TRANSFORM_HEADERS
            OUTPUT_DIR "${TRANSFORM_DIR}"
            OUTPUT_VAR _unused_example_gen
            INCLUDE_DIRS "${SOURCE_DIR}/src" "${SOURCE_DIR}/src/modules" ${_awm_inc}
        )
        foreach(_mname IN LISTS REDIS_EXAMPLE_MODULE_NAMES)
            add_library(${_mname} SHARED "${TRANSFORM_DIR}/src/modules/${_mname}.c")
            target_include_directories(${_mname} BEFORE PRIVATE "${TRANSFORM_DIR}/src" "${GEN_INC_DIR}")
            set_target_properties(${_mname} PROPERTIES
                PREFIX ""
                WINDOWS_EXPORT_ALL_SYMBOLS ON
            )
            redis_apply_common_target_flags(${_mname} FALSE)
        endforeach()
    endif()

    # 5. Dynamic test modules (tests/modules/*.c -> .dll on Windows / .so / .dylib on Unix)
    if(BUILD_TESTING AND BUILD_TEST_MODULES AND REDIS_TEST_MODULE_NAMES)
        set(_test_mod_raw_srcs "")
        foreach(_mname IN LISTS REDIS_TEST_MODULE_NAMES)
            list(APPEND _test_mod_raw_srcs "${SOURCE_DIR}/tests/modules/${_mname}.c")
        endforeach()
        auto_win_msvc_transform_sources(
            SOURCES ${_test_mod_raw_srcs}
            SOURCE_ROOT "${SOURCE_DIR}"
            TRANSFORM_HEADERS
            OUTPUT_DIR "${TRANSFORM_DIR}"
            OUTPUT_VAR _unused_test_mod_gen
            INCLUDE_DIRS "${SOURCE_DIR}/src" "${SOURCE_DIR}/tests/modules" ${_awm_inc}
        )
        foreach(_mname IN LISTS REDIS_TEST_MODULE_NAMES)
            add_library(${_mname} SHARED "${TRANSFORM_DIR}/tests/modules/${_mname}.c")
            target_include_directories(${_mname} BEFORE PRIVATE
                "${TRANSFORM_DIR}/src"
                "${TRANSFORM_DIR}/tests/modules"
                "${GEN_INC_DIR}"
            )
            set_target_properties(${_mname} PROPERTIES
                PREFIX ""
                WINDOWS_EXPORT_ALL_SYMBOLS ON
                LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/modules"
                RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/modules"
            )
            redis_apply_common_target_flags(${_mname} FALSE)
        endforeach()
    endif()
endfunction()
