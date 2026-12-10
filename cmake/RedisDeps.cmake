#[=======================================================================[.rst:
RedisDeps
---------

Out-of-tree build definitions for upstream Redis bundled C dependencies:
``fpconv``, ``hdr_histogram``, ``hiredis``, ``linenoise``, ``lualib`` (Lua 5.1 +
cjson/cmsgpack/struct/bit), ``xxhash``, and ``tre``.

Every dependency C source and local header under ``${REDIS_SOURCE_DIR}/deps``
is lowered out-of-tree into ``${REDIS_TRANSFORM_DIR}/deps`` via
``auto_win_msvc_transform_sources`` without modifying ``${REDIS_SOURCE_DIR}``.
#]=======================================================================]

include_guard(GLOBAL)

#[=======================================================================[.rst:
.. command:: redis_apply_dep_platform_settings

  Applies common platform compile options and ``auto-win-msvc`` linkage to a
  bundled dependency library target::

    redis_apply_dep_platform_settings(<target>)

  Ensures ``POSITION_INDEPENDENT_CODE`` is enabled and links ``auto-win-msvc``
  on Windows/MSVC targets so exported POSIX headers are available directly.
#]=======================================================================]
function(redis_apply_dep_platform_settings TARGET_NAME)
    set_target_properties(${TARGET_NAME} PROPERTIES POSITION_INDEPENDENT_CODE ON)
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
        )
    endif()
    if((MSVC OR WIN32) AND TARGET auto-win-msvc)
        target_link_libraries(${TARGET_NAME} PUBLIC auto-win-msvc)
    endif()
endfunction()

#[=======================================================================[.rst:
.. command:: redis_add_bundled_dependencies

  Transforms and defines static library targets for all bundled Redis
  dependencies from ``<source_dir>/deps`` into ``<transform_dir>/deps``::

    redis_add_bundled_dependencies(<source_dir> <transform_dir>)

  Creates targets: ``fpconv``, ``hdr_histogram``, ``hiredis`` (and alias
  ``hiredis::hiredis``), ``linenoise``, ``lualib``, ``xxhash``, and ``tre``.
#]=======================================================================]
function(redis_add_bundled_dependencies SOURCE_DIR TRANSFORM_DIR)
    set(_awm_inc "")
    if(TARGET auto-win-msvc)
        get_target_property(_awm_iface_inc auto-win-msvc INTERFACE_INCLUDE_DIRECTORIES)
        if(_awm_iface_inc)
            foreach(_inc_item IN LISTS _awm_iface_inc)
                if(NOT "${_inc_item}" MATCHES "^\\$<" AND EXISTS "${_inc_item}")
                    list(APPEND _awm_inc "${_inc_item}")
                endif()
            endforeach()
        endif()
    endif()
    if(DEFINED auto_win_msvc_SOURCE_DIR AND EXISTS "${auto_win_msvc_SOURCE_DIR}/include")
        list(APPEND _awm_inc "${auto_win_msvc_SOURCE_DIR}/include")
    endif()
    if(EXISTS "${CMAKE_BINARY_DIR}/posix_includes")
        list(APPEND _awm_inc "${CMAKE_BINARY_DIR}/posix_includes")
    endif()

    # 1. fpconv
    auto_win_msvc_transform_sources(
        SOURCES "${SOURCE_DIR}/deps/fpconv/fpconv_dtoa.c"
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _fpconv_gen_srcs
        INCLUDE_DIRS "${SOURCE_DIR}/deps/fpconv" ${_awm_inc}
    )
    add_library(fpconv STATIC ${_fpconv_gen_srcs})
    target_include_directories(fpconv PUBLIC "${TRANSFORM_DIR}/deps/fpconv")
    redis_apply_dep_platform_settings(fpconv)

    # 2. xxhash
    auto_win_msvc_transform_sources(
        SOURCES "${SOURCE_DIR}/deps/xxhash/xxhash.c"
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _xxhash_gen_srcs
        INCLUDE_DIRS "${SOURCE_DIR}/deps/xxhash" ${_awm_inc}
    )
    add_library(xxhash STATIC ${_xxhash_gen_srcs})
    target_include_directories(xxhash PUBLIC "${TRANSFORM_DIR}/deps/xxhash")
    redis_apply_dep_platform_settings(xxhash)

    # 3. hdr_histogram
    auto_win_msvc_transform_sources(
        SOURCES "${SOURCE_DIR}/deps/hdr_histogram/hdr_histogram.c"
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _hdr_gen_srcs
        INCLUDE_DIRS "${SOURCE_DIR}/deps/hdr_histogram" ${_awm_inc}
    )
    add_library(hdr_histogram STATIC ${_hdr_gen_srcs})
    target_include_directories(hdr_histogram PUBLIC "${TRANSFORM_DIR}/deps/hdr_histogram")
    target_compile_definitions(hdr_histogram PRIVATE "HDR_MALLOC_INCLUDE=\"hdr_redis_malloc.h\"")
    redis_apply_dep_platform_settings(hdr_histogram)

    # 4. linenoise
    auto_win_msvc_transform_sources(
        SOURCES "${SOURCE_DIR}/deps/linenoise/linenoise.c"
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _linenoise_gen_srcs
        INCLUDE_DIRS "${SOURCE_DIR}/deps/linenoise" ${_awm_inc}
    )
    add_library(linenoise STATIC ${_linenoise_gen_srcs})
    target_include_directories(linenoise PUBLIC "${TRANSFORM_DIR}/deps/linenoise")
    redis_apply_dep_platform_settings(linenoise)

    # 5. hiredis (isolated include path so deps/hiredis uses its own sds.h and dict.c)
    set(_hiredis_raw_srcs
        "${SOURCE_DIR}/deps/hiredis/alloc.c"
        "${SOURCE_DIR}/deps/hiredis/async.c"
        "${SOURCE_DIR}/deps/hiredis/hiredis.c"
        "${SOURCE_DIR}/deps/hiredis/net.c"
        "${SOURCE_DIR}/deps/hiredis/read.c"
        "${SOURCE_DIR}/deps/hiredis/sds.c"
        "${SOURCE_DIR}/deps/hiredis/sockcompat.c"
    )
    auto_win_msvc_transform_sources(
        SOURCES ${_hiredis_raw_srcs}
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _hiredis_gen_srcs
        INCLUDE_DIRS "${SOURCE_DIR}/deps/hiredis" ${_awm_inc}
    )
    add_library(hiredis STATIC ${_hiredis_gen_srcs})
    add_library(hiredis::hiredis ALIAS hiredis)
    target_include_directories(hiredis PRIVATE "${TRANSFORM_DIR}/deps/hiredis")
    target_include_directories(hiredis INTERFACE "${TRANSFORM_DIR}/deps/hiredis")
    if(WIN32)
        target_link_libraries(hiredis PUBLIC ws2_32 crypt32)
    elseif(CMAKE_SYSTEM_NAME MATCHES "FreeBSD")
        target_link_libraries(hiredis PUBLIC m)
    endif()
    redis_apply_dep_platform_settings(hiredis)

    # 6. lualib (Lua 5.1 core + standard libs + Redis bundled C modules, excluding lua.c/luac.c CLI mains)
    set(_lua_dir "${SOURCE_DIR}/deps/lua/src")
    set(_lua_raw_srcs
        "${_lua_dir}/fpconv.c"
        "${_lua_dir}/lapi.c"
        "${_lua_dir}/lauxlib.c"
        "${_lua_dir}/lbaselib.c"
        "${_lua_dir}/lcode.c"
        "${_lua_dir}/ldblib.c"
        "${_lua_dir}/ldebug.c"
        "${_lua_dir}/ldo.c"
        "${_lua_dir}/ldump.c"
        "${_lua_dir}/lfunc.c"
        "${_lua_dir}/lgc.c"
        "${_lua_dir}/linit.c"
        "${_lua_dir}/liolib.c"
        "${_lua_dir}/llex.c"
        "${_lua_dir}/lmathlib.c"
        "${_lua_dir}/lmem.c"
        "${_lua_dir}/loadlib.c"
        "${_lua_dir}/lobject.c"
        "${_lua_dir}/lopcodes.c"
        "${_lua_dir}/loslib.c"
        "${_lua_dir}/lparser.c"
        "${_lua_dir}/lstate.c"
        "${_lua_dir}/lstring.c"
        "${_lua_dir}/lstrlib.c"
        "${_lua_dir}/ltable.c"
        "${_lua_dir}/ltablib.c"
        "${_lua_dir}/ltm.c"
        "${_lua_dir}/lua_bit.c"
        "${_lua_dir}/lua_cjson.c"
        "${_lua_dir}/lua_cmsgpack.c"
        "${_lua_dir}/lua_struct.c"
        "${_lua_dir}/lundump.c"
        "${_lua_dir}/lvm.c"
        "${_lua_dir}/lzio.c"
        "${_lua_dir}/strbuf.c"
    )
    auto_win_msvc_transform_sources(
        SOURCES ${_lua_raw_srcs}
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _lua_gen_srcs
        INCLUDE_DIRS "${_lua_dir}" ${_awm_inc}
    )
    add_library(lualib STATIC ${_lua_gen_srcs})
    target_include_directories(lualib PUBLIC "${TRANSFORM_DIR}/deps/lua/src")
    target_compile_definitions(lualib PRIVATE LUA_ANSI ENABLE_CJSON_GLOBAL)
    if(UNIX)
        target_compile_definitions(lualib PRIVATE LUA_USE_MKSTEMP)
    endif()
    redis_apply_dep_platform_settings(lualib)

    # 7. tre (keep local_includes PRIVATE so tre's legacy regex.h never shadows system/POSIX <regex.h>)
    set(_tre_lib_dir "${SOURCE_DIR}/deps/tre/lib")
    set(_tre_raw_srcs
        "${_tre_lib_dir}/regcomp.c"
        "${_tre_lib_dir}/regerror.c"
        "${_tre_lib_dir}/regexec.c"
        "${_tre_lib_dir}/tre-ast.c"
        "${_tre_lib_dir}/tre-compile.c"
        "${_tre_lib_dir}/tre-filter.c"
        "${_tre_lib_dir}/tre-match-backtrack.c"
        "${_tre_lib_dir}/tre-match-parallel.c"
        "${_tre_lib_dir}/tre-mem.c"
        "${_tre_lib_dir}/tre-parse.c"
        "${_tre_lib_dir}/tre-stack.c"
        "${_tre_lib_dir}/xmalloc.c"
    )
    auto_win_msvc_transform_sources(
        SOURCES ${_tre_raw_srcs}
        SOURCE_ROOT "${SOURCE_DIR}"
        TRANSFORM_HEADERS
        OUTPUT_DIR "${TRANSFORM_DIR}"
        OUTPUT_VAR _tre_gen_srcs
        INCLUDE_DIRS "${SOURCE_DIR}/deps/tre/local_includes" "${_tre_lib_dir}" ${_awm_inc}
    )
    add_library(tre STATIC ${_tre_gen_srcs})
    target_include_directories(tre PRIVATE
        "${TRANSFORM_DIR}/deps/tre/local_includes"
        "${TRANSFORM_DIR}/deps/tre/lib"
    )
    target_compile_definitions(tre PRIVATE TRE_REGEX_T_FIELD=value)
    redis_apply_dep_platform_settings(tre)
endfunction()
