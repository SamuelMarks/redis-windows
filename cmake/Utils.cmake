#[=======================================================================[.rst:
Utils
-----

Out-of-tree utility functions for the ``redis-windows`` CMake build system.

Provides read-only version inspection of ``${REDIS_SOURCE_DIR}/src/version.h``,
host distribution detection for ``CPack``, boolean/module build-option parsing,
and ``release.h`` build-metadata header generation inside ``${CMAKE_BINARY_DIR}``
without writing to ``${REDIS_SOURCE_DIR}``.
#]=======================================================================]

include_guard(GLOBAL)

#[=======================================================================[.rst:
.. command:: redis_get_distro_name

  Determines a lowercase host distribution identifier for packaging::

    redis_get_distro_name(<out_var>)

  Sets ``<out_var>`` in the caller's scope to ``windows``, ``darwin``,
  ``freebsd``, an ``/etc/os-release`` ``ID`` value on Linux, or ``unknown``.
#]=======================================================================]
function(redis_get_distro_name DISTRO_NAME)
    if(WIN32)
        set(${DISTRO_NAME} "windows" PARENT_SCOPE)
    elseif(APPLE)
        set(${DISTRO_NAME} "darwin" PARENT_SCOPE)
    elseif(CMAKE_SYSTEM_NAME MATCHES "^.*BSD$|DragonFly")
        set(${DISTRO_NAME} "freebsd" PARENT_SCOPE)
    elseif(UNIX AND EXISTS "/etc/os-release")
        file(READ "/etc/os-release" _os_release_content)
        string(REGEX MATCH "(^|\n)ID=\"?([A-Za-z0-9_-]+)\"?" _match "${_os_release_content}")
        if(CMAKE_MATCH_2)
            set(${DISTRO_NAME} "${CMAKE_MATCH_2}" PARENT_SCOPE)
        else()
            set(${DISTRO_NAME} "linux" PARENT_SCOPE)
        endif()
    else()
        set(${DISTRO_NAME} "unknown" PARENT_SCOPE)
    endif()
endfunction()

#[=======================================================================[.rst:
.. command:: redis_parse_version

  Extracts ``REDIS_VERSION`` components from ``${REDIS_SOURCE_DIR}/src/version.h``
  without modifying any upstream file::

    redis_parse_version(<source_dir> <out_major> <out_minor> <out_patch>)

  Populates ``<out_major>``, ``<out_minor>``, and ``<out_patch>`` with integer
  version components suitable for ``project(... VERSION ...)`` and WiX/NSIS CPack.
#]=======================================================================]
function(redis_parse_version SOURCE_DIR OUT_MAJOR OUT_MINOR OUT_PATCH)
    set(_major "8")
    set(_minor "0")
    set(_patch "0")
    if(EXISTS "${SOURCE_DIR}/src/version.h")
        file(STRINGS "${SOURCE_DIR}/src/version.h" _version_lines REGEX "^#define[ \t]+REDIS_VERSION[ \t]+")
        foreach(_line IN LISTS _version_lines)
            if(_line MATCHES "\"([0-9]+)\\.([0-9]+)\\.([0-9]+)")
                set(_major "${CMAKE_MATCH_1}")
                set(_minor "${CMAKE_MATCH_2}")
                set(_patch "${CMAKE_MATCH_3}")
                break()
            endif()
        endforeach()
    endif()
    message(STATUS "Detected Redis version: ${_major}.${_minor}.${_patch}")
    set(${OUT_MAJOR} "${_major}" PARENT_SCOPE)
    set(${OUT_MINOR} "${_minor}" PARENT_SCOPE)
    set(${OUT_PATCH} "${_patch}" PARENT_SCOPE)
endfunction()

#[=======================================================================[.rst:
.. command:: redis_parse_build_option

  Normalizes a Redis tri-state build option (``OFF``/``0``/``no``, ``ON``/``1``/``yes``,
  or ``module``)::

    redis_parse_build_option(<option_value> <out_enum_var>)

  Sets ``<out_enum_var>`` to ``0`` (disabled), ``1`` (built-in), or ``2`` (module).
#]=======================================================================]
function(redis_parse_build_option OPTION_VALUE OUT_ARG_ENUM)
    string(TOLOWER "${OPTION_VALUE}" _norm)
    if(_norm STREQUAL "yes" OR _norm STREQUAL "1" OR _norm STREQUAL "on" OR _norm STREQUAL "true")
        set(${OUT_ARG_ENUM} 1 PARENT_SCOPE)
    elseif(_norm STREQUAL "no" OR _norm STREQUAL "0" OR _norm STREQUAL "off" OR _norm STREQUAL "false" OR _norm STREQUAL "")
        set(${OUT_ARG_ENUM} 0 PARENT_SCOPE)
    elseif(_norm STREQUAL "module")
        set(${OUT_ARG_ENUM} 2 PARENT_SCOPE)
    else()
        message(FATAL_ERROR "Invalid Redis build option '${OPTION_VALUE}' (expected ON, OFF, 1, 0, yes, no, or module)")
    endif()
endfunction()

#[=======================================================================[.rst:
.. command:: redis_generate_release_header

  Generates an out-of-tree ``release.h`` build-metadata header inside
  ``<output_dir>/release.h`` using read-only ``git rev-parse`` queries when
  available::

    redis_generate_release_header(<source_dir> <output_dir>)

  Never writes to ``<source_dir>``.
#]=======================================================================]
function(redis_generate_release_header SOURCE_DIR OUTPUT_DIR)
    set(_git_sha1 "00000000")
    find_package(Git QUIET)
    if(GIT_FOUND AND EXISTS "${SOURCE_DIR}/.git")
        execute_process(
            COMMAND "${GIT_EXECUTABLE}" -C "${SOURCE_DIR}" rev-parse --short=8 HEAD
            RESULT_VARIABLE _git_rc
            OUTPUT_VARIABLE _git_out
            OUTPUT_STRIP_TRAILING_WHITESPACE
            ERROR_QUIET
        )
        if(_git_rc EQUAL 0 AND NOT "${_git_out}" STREQUAL "")
            set(_git_sha1 "${_git_out}")
        endif()
    endif()

    file(MAKE_DIRECTORY "${OUTPUT_DIR}")
    file(WRITE "${OUTPUT_DIR}/release.h"
"#ifndef REDIS_WINDOWS_GENERATED_RELEASE_H
#define REDIS_WINDOWS_GENERATED_RELEASE_H
#define REDIS_GIT_SHA1 \"${_git_sha1}\"
#define REDIS_GIT_DIRTY \"0\"
#define REDIS_BUILD_ID \"redis-windows\"
#include \"version.h\"
#define REDIS_BUILD_ID_RAW REDIS_VERSION REDIS_BUILD_ID REDIS_GIT_DIRTY REDIS_GIT_SHA1
#endif
")
endfunction()
