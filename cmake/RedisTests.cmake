#[=======================================================================[.rst:
RedisTests
----------

Out-of-tree CTest registration for ``redis-windows``.

Registers:
1. Internal ``redis-server test <unit>`` data-structure unit tests (including
   ``sds`` 1 MB stack buffer verification under ``/STACK:8388608``).
2. Functional protocol, Lua (``EVAL`` / ``EVALSHA`` / ``EVAL_RO``), dynamic
   Windows ``.dll`` / ``.so`` module loading (``MODULE LOAD``), and RDB/AOF
   persistence + ``fsyncFileDir`` + shared-read ``server.logfile`` tests on
   ephemeral TCP ports (``>= 26379``).
3. Unmodified upstream Tcl test units executed via an out-of-tree Tcl launcher
   inside ``${CMAKE_BINARY_DIR}`` without modifying ``${REDIS_SOURCE_DIR}/tests``.
4. ``test_upstream_immutability`` asserting ``git -C "${REDIS_SOURCE_DIR}" status --porcelain``
   remains completely empty after configure, build, and all CTests.
#]=======================================================================]

include_guard(GLOBAL)

#[=======================================================================[.rst:
.. command:: redis_register_ctests

  Configures and registers all out-of-tree CTest targets in ``${CMAKE_BINARY_DIR}``::

    redis_register_ctests(<source_dir> <repo_root>)
#]=======================================================================]
function(redis_register_ctests SOURCE_DIR REPO_ROOT)
    find_package(Python3 COMPONENTS Interpreter REQUIRED)
    find_program(TCLSH_EXECUTABLE NAMES tclsh tclsh8.6 tclsh9.0)

    set(_driver_script "${REPO_ROOT}/scripts/redis_ctest_driver.py")
    set(_test_env "")
    if(DEFINED ENV{WINEPREFIX} AND NOT "$ENV{WINEPREFIX}" STREQUAL "")
        list(APPEND _test_env "WINEPREFIX=$ENV{WINEPREFIX}")
    elseif(CMAKE_CROSSCOMPILING_EMULATOR)
        if(DEFINED ENV{TMPDIR} AND NOT "$ENV{TMPDIR}" STREQUAL "")
            list(APPEND _test_env "WINEPREFIX=$ENV{TMPDIR}/wine_redis_windows")
        else()
            list(APPEND _test_env "WINEPREFIX=/tmp/wine_redis_windows")
        endif()
    endif()
    list(APPEND _test_env "PYTHONDONTWRITEBYTECODE=1")

    set(_emu_args "")
    if(CMAKE_CROSSCOMPILING_EMULATOR)
        list(GET CMAKE_CROSSCOMPILING_EMULATOR 0 _emu_bin)
        list(APPEND _emu_args "--emulator" "${_emu_bin}")
    endif()

    set(_all_functional_tests "")

    # 1. Key internal Redis C unit tests (`redis-server test <name>`)
    set(_internal_units
        sds
        dict
        zmalloc
        util
        endianconv
        sha1test
        intset
        ziplist
        listpack
        rax
    )
    foreach(_unit IN LISTS _internal_units)
        set(_tname "test_internal_${_unit}")
        add_test(
            NAME "${_tname}"
            COMMAND redis-server test "${_unit}"
            WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
        )
        set_tests_properties("${_tname}" PROPERTIES
            TIMEOUT 180
            ENVIRONMENT "${_test_env}"
        )
        list(APPEND _all_functional_tests "${_tname}")
    endforeach()

    # 2. Core protocol commands (PING, SET/GET, HSET/HEXPIRE, LPUSH/RPOP, ZADD/ZRANGE)
    add_test(
        NAME test_protocol_commands
        COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
            --suite protocol
            --redis-server "$<TARGET_FILE:redis-server>"
            --redis-cli "$<TARGET_FILE:redis-cli>"
            --work-root "${CMAKE_BINARY_DIR}/ctest_work"
            ${_emu_args}
        WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
    )
    set_tests_properties(test_protocol_commands PROPERTIES
        TIMEOUT 180
        ENVIRONMENT "${_test_env}"
    )
    list(APPEND _all_functional_tests test_protocol_commands)

    # 3. Lua scripting (EVAL, EVALSHA, EVAL_RO, EVALSHA_RO read-only enforcement)
    add_test(
        NAME test_lua_scripting
        COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
            --suite lua
            --redis-server "$<TARGET_FILE:redis-server>"
            --redis-cli "$<TARGET_FILE:redis-cli>"
            --work-root "${CMAKE_BINARY_DIR}/ctest_work"
            ${_emu_args}
        WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
    )
    set_tests_properties(test_lua_scripting PROPERTIES
        TIMEOUT 180
        ENVIRONMENT "${_test_env}"
    )
    list(APPEND _all_functional_tests test_lua_scripting)

    # 4. Dynamic Windows .dll / Unix .so module loading (MODULE LOAD, S_IXUSR, RM_GetApi LLP64)
    if(BUILD_TEST_MODULES AND TARGET basics AND TARGET commandfilter)
        add_test(
            NAME test_module_load_dll
            COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
                --suite module
                --redis-server "$<TARGET_FILE:redis-server>"
                --redis-cli "$<TARGET_FILE:redis-cli>"
                --module-lib "$<TARGET_FILE:basics>"
                --secondary-module-lib "$<TARGET_FILE:commandfilter>"
                --work-root "${CMAKE_BINARY_DIR}/ctest_work"
                ${_emu_args}
            WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
        )
        set_tests_properties(test_module_load_dll PROPERTIES
            TIMEOUT 180
            ENVIRONMENT "${_test_env}"
        )
        list(APPEND _all_functional_tests test_module_load_dll)
    endif()

    # 5. RDB/AOF persistence (SAVE, redis-check-rdb, redis-check-aof, fsyncFileDir, shared-read logfile)
    add_test(
        NAME test_persistence_rdb_aof
        COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
            --suite persistence
            --redis-server "$<TARGET_FILE:redis-server>"
            --redis-cli "$<TARGET_FILE:redis-cli>"
            --check-rdb "$<TARGET_FILE_DIR:redis-server>/redis-check-rdb${CMAKE_EXECUTABLE_SUFFIX}"
            --check-aof "$<TARGET_FILE_DIR:redis-server>/redis-check-aof${CMAKE_EXECUTABLE_SUFFIX}"
            --work-root "${CMAKE_BINARY_DIR}/ctest_work"
            ${_emu_args}
        WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
    )
    set_tests_properties(test_persistence_rdb_aof PROPERTIES
        TIMEOUT 240
        ENVIRONMENT "${_test_env}"
    )
    list(APPEND _all_functional_tests test_persistence_rdb_aof)

    # 6. Out-of-tree upstream Tcl test runner (zero modifications to ${REDIS_SOURCE_DIR}/tests)
    if(TCLSH_EXECUTABLE AND EXISTS "${SOURCE_DIR}/tests/test_helper.tcl")
        set(_tcl_units
            "unit/protocol"
            "unit/quit"
            "unit/multi"
        )
        foreach(_tcl_unit IN LISTS _tcl_units)
            string(REGEX REPLACE "[^A-Za-z0-9_]" "_" _tcl_slug "${_tcl_unit}")
            set(_tcl_test_name "test_tcl_${_tcl_slug}")
            add_test(
                NAME "${_tcl_test_name}"
                COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
                    --suite tcl
                    --redis-server "$<TARGET_FILE:redis-server>"
                    --redis-cli "$<TARGET_FILE:redis-cli>"
                    --redis-source-dir "${SOURCE_DIR}"
                    --tclsh "${TCLSH_EXECUTABLE}"
                    --tcl-unit "${_tcl_unit}"
                    --work-root "${CMAKE_BINARY_DIR}/ctest_work"
                    ${_emu_args}
                WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
            )
            set_tests_properties("${_tcl_test_name}" PROPERTIES
                TIMEOUT 300
                ENVIRONMENT "${_test_env}"
            )
            list(APPEND _all_functional_tests "${_tcl_test_name}")
        endforeach()

        # Out-of-tree Tcl launcher test for hash-field-expire (`external:skip` bypassed via
        # generated launcher in ${CMAKE_BINARY_DIR} without modifying ${REDIS_SOURCE_DIR}/tests)
        add_test(
            NAME test_tcl_unit_type_hash_field_expire
            COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
                --suite tcl-launcher
                --redis-server "$<TARGET_FILE:redis-server>"
                --redis-cli "$<TARGET_FILE:redis-cli>"
                --redis-source-dir "${SOURCE_DIR}"
                --tclsh "${TCLSH_EXECUTABLE}"
                --tcl-unit "unit/type/hash-field-expire"
                --tcl-only "HEXPIRE/HEXPIREAT/HPEXPIRE/HPEXPIREAT - Returns array if the key does not exist"
                --work-root "${CMAKE_BINARY_DIR}/ctest_work"
                ${_emu_args}
            WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
        )
        set_tests_properties(test_tcl_unit_type_hash_field_expire PROPERTIES
            TIMEOUT 300
            ENVIRONMENT "${_test_env}"
        )
        list(APPEND _all_functional_tests test_tcl_unit_type_hash_field_expire)
    endif()

    # 7. Upstream immutability gate (runs after all functional & Tcl tests complete)
    add_test(
        NAME test_upstream_immutability
        COMMAND "${Python3_EXECUTABLE}" "${_driver_script}"
            --suite immutability
            --redis-source-dir "${SOURCE_DIR}"
            --work-root "${CMAKE_BINARY_DIR}/ctest_work"
        WORKING_DIRECTORY "${CMAKE_BINARY_DIR}"
    )
    set_tests_properties(test_upstream_immutability PROPERTIES
        TIMEOUT 60
        DEPENDS "${_all_functional_tests}"
        ENVIRONMENT "${_test_env}"
    )
endfunction()
