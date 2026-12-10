#[=======================================================================[.rst:
Packaging
---------

Out-of-tree ``CPack`` configuration for ``redis-windows`` binary archives and
Windows installers (``.zip``, ``.msi`` via WiX, ``.exe`` via NSIS, and ``.deb``
on Debian/Ubuntu hosts).
#]=======================================================================]

include_guard(GLOBAL)

#[=======================================================================[.rst:
.. command:: redis_configure_packaging

  Configures ``CPack`` variables for packaging built Redis executables and
  Windows service metadata without writing to ``<source_dir>``::

    redis_configure_packaging(<source_dir> <major> <minor> <patch>)
#]=======================================================================]
function(redis_configure_packaging SOURCE_DIR VER_MAJOR VER_MINOR VER_PATCH)
    set(CPACK_PACKAGE_NAME "redis" PARENT_SCOPE)
    set(CPACK_PACKAGE_VENDOR "Redis" PARENT_SCOPE)
    set(CPACK_PACKAGE_VERSION_MAJOR "${VER_MAJOR}" PARENT_SCOPE)
    set(CPACK_PACKAGE_VERSION_MINOR "${VER_MINOR}" PARENT_SCOPE)
    set(CPACK_PACKAGE_VERSION_PATCH "${VER_PATCH}" PARENT_SCOPE)
    set(CPACK_PACKAGE_CONTACT "maintainers@lists.redis.io" PARENT_SCOPE)
    set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Redis high-performance key/value datastore" PARENT_SCOPE)
    if(EXISTS "${SOURCE_DIR}/LICENSE.txt")
        set(CPACK_RESOURCE_FILE_LICENSE "${SOURCE_DIR}/LICENSE.txt" PARENT_SCOPE)
    endif()
    if(EXISTS "${SOURCE_DIR}/README.md")
        set(CPACK_RESOURCE_FILE_README "${SOURCE_DIR}/README.md" PARENT_SCOPE)
    endif()
    set(CPACK_STRIP_FILES TRUE PARENT_SCOPE)

    redis_get_distro_name(_distro_name)
    message(STATUS "Packaging host distribution: ${_distro_name}")
    if(_distro_name MATCHES "^(ubuntu|debian|mint)$")
        set(CPACK_PACKAGING_INSTALL_PREFIX "/opt/redis" PARENT_SCOPE)
        set(CPACK_DEBIAN_PACKAGE_MAINTAINER "Redis contributors" PARENT_SCOPE)
        set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON PARENT_SCOPE)
        set(CPACK_DEBIAN_FILE_NAME DEB-DEFAULT PARENT_SCOPE)
        set(CPACK_GENERATOR "DEB" PARENT_SCOPE)
    endif()
endfunction()
