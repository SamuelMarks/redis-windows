#[=======================================================================[.rst:
SourceFiles
-----------

Canonical out-of-tree source file manifests for upstream Redis executables,
built-in vector-sets module, example modules, and dynamic test modules.

All paths are rooted in ``${REDIS_SOURCE_DIR}`` and treated as strictly
read-only inputs to ``auto_win_msvc_transform_sources``.
#]=======================================================================]

include_guard(GLOBAL)

#[=======================================================================[.rst:
.. command:: redis_collect_source_lists

  Populates caller-scope source lists for ``redis-server``, ``redis-cli``,
  ``redis-benchmark``, ``vector-sets``, example modules, and test modules::

    redis_collect_source_lists(<source_dir>)

  Defines the following variables in ``PARENT_SCOPE``:
  - ``REDIS_SERVER_RAW_SRCS``
  - ``REDIS_CLI_RAW_SRCS``
  - ``REDIS_BENCHMARK_RAW_SRCS``
  - ``REDIS_VEC_SETS_RAW_SRCS``
  - ``REDIS_ALL_CORE_RAW_SRCS``
  - ``REDIS_EXAMPLE_MODULE_NAMES``
  - ``REDIS_TEST_MODULE_NAMES``
#]=======================================================================]
function(redis_collect_source_lists SOURCE_DIR)
    set(_server_names
        acl.c
        adlist.c
        ae.c
        anet.c
        aof.c
        bio.c
        bitops.c
        bless.c
        blocked.c
        call_reply.c
        childinfo.c
        chk.c
        client_comp.c
        cluster.c
        cluster_asm.c
        cluster_legacy.c
        cluster_slot_stats.c
        commands.c
        config.c
        connection.c
        crc16.c
        crc64.c
        crccombine.c
        crcspeed.c
        db.c
        debug.c
        defrag.c
        dict.c
        ebuckets.c
        endianconv.c
        entry.c
        estore.c
        eval.c
        eventnotifier.c
        evict.c
        expire.c
        fast_float_strtod.c
        function_lua.c
        functions.c
        fwtree.c
        gcra.c
        geo.c
        geohash.c
        geohash_helper.c
        hotkeys.c
        hyperloglog.c
        intset.c
        iothread.c
        keymeta.c
        kvstore.c
        latency.c
        lazyfree.c
        listpack.c
        localtime.c
        logreqres.c
        lolwut.c
        lolwut5.c
        lolwut6.c
        lolwut8.c
        lzf_c.c
        lzf_d.c
        memory_prefetch.c
        memtest.c
        module.c
        monotonic.c
        mstr.c
        mt19937-64.c
        multi.c
        networking.c
        notify.c
        object.c
        pqsort.c
        pubsub.c
        quicklist.c
        rand.c
        rax.c
        rdb.c
        redis-check-aof.c
        redis-check-rdb.c
        release.c
        replication.c
        resp_parser.c
        rio.c
        script.c
        script_lua.c
        sds.c
        sentinel.c
        server.c
        setcpuaffinity.c
        setproctitle.c
        sha1.c
        sha256.c
        siphash.c
        slowlog.c
        socket.c
        sort.c
        sparkline.c
        sparsearray.c
        strl.c
        syncio.c
        syscheck.c
        t_array.c
        t_hash.c
        t_list.c
        t_set.c
        t_stream.c
        t_string.c
        t_zset.c
        threads_mngr.c
        timeout.c
        tls.c
        tracking.c
        unix.c
        util.c
        vector.c
        ziplist.c
        zipmap.c
        zmalloc.c
    )

    set(_cli_names
        adlist.c
        ae.c
        anet.c
        cli_commands.c
        cli_common.c
        crc16.c
        crc64.c
        crccombine.c
        crcspeed.c
        dict.c
        monotonic.c
        mt19937-64.c
        redis-cli.c
        redisassert.c
        release.c
        siphash.c
        strl.c
        zmalloc.c
    )

    set(_benchmark_names
        adlist.c
        ae.c
        anet.c
        cli_common.c
        crc16.c
        crc64.c
        crccombine.c
        crcspeed.c
        dict.c
        monotonic.c
        mt19937-64.c
        redis-benchmark.c
        redisassert.c
        release.c
        siphash.c
        strl.c
        zmalloc.c
    )

    set(_server_srcs "")
    foreach(_f IN LISTS _server_names)
        if(EXISTS "${SOURCE_DIR}/src/${_f}")
            list(APPEND _server_srcs "${SOURCE_DIR}/src/${_f}")
        endif()
    endforeach()

    set(_cli_srcs "")
    foreach(_f IN LISTS _cli_names)
        if(EXISTS "${SOURCE_DIR}/src/${_f}")
            list(APPEND _cli_srcs "${SOURCE_DIR}/src/${_f}")
        endif()
    endforeach()

    set(_bench_srcs "")
    foreach(_f IN LISTS _benchmark_names)
        if(EXISTS "${SOURCE_DIR}/src/${_f}")
            list(APPEND _bench_srcs "${SOURCE_DIR}/src/${_f}")
        endif()
    endforeach()

    set(_vec_srcs "")
    if(BUILD_VECTOR_SETS)
        foreach(_vf hnsw.c vset.c vset_config.c)
            if(EXISTS "${SOURCE_DIR}/modules/vector-sets/${_vf}")
                list(APPEND _vec_srcs "${SOURCE_DIR}/modules/vector-sets/${_vf}")
            endif()
        endforeach()
    endif()

    set(_all_core ${_server_srcs} ${_cli_srcs} ${_bench_srcs} ${_vec_srcs})
    list(REMOVE_DUPLICATES _all_core)

    set(_example_modules "")
    file(GLOB _example_c_files "${SOURCE_DIR}/src/modules/*.c")
    foreach(_ef IN LISTS _example_c_files)
        get_filename_component(_ename "${_ef}" NAME_WE)
        list(APPEND _example_modules "${_ename}")
    endforeach()
    list(SORT _example_modules)

    set(_test_modules "")
    file(GLOB _test_mod_c_files "${SOURCE_DIR}/tests/modules/*.c")
    foreach(_tf IN LISTS _test_mod_c_files)
        get_filename_component(_tname "${_tf}" NAME_WE)
        list(APPEND _test_modules "${_tname}")
    endforeach()
    list(SORT _test_modules)

    set(REDIS_SERVER_RAW_SRCS "${_server_srcs}" PARENT_SCOPE)
    set(REDIS_CLI_RAW_SRCS "${_cli_srcs}" PARENT_SCOPE)
    set(REDIS_BENCHMARK_RAW_SRCS "${_bench_srcs}" PARENT_SCOPE)
    set(REDIS_VEC_SETS_RAW_SRCS "${_vec_srcs}" PARENT_SCOPE)
    set(REDIS_ALL_CORE_RAW_SRCS "${_all_core}" PARENT_SCOPE)
    set(REDIS_EXAMPLE_MODULE_NAMES "${_example_modules}" PARENT_SCOPE)
    set(REDIS_TEST_MODULE_NAMES "${_test_modules}" PARENT_SCOPE)
endfunction()
