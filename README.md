Redis for Windows (Zero-Patch Out-of-Tree MSVC Build)
=====================================================

[![License](https://img.shields.io/badge/license-Apache--2.0%20OR%20MIT-blue.svg)](https://opensource.org/licenses/Apache-2.0)
[![Build and Release for Windows](https://github.com/SamuelMarks/redis-windows/actions/workflows/release.yml/badge.svg)](https://github.com/SamuelMarks/redis-windows/actions/workflows/release.yml)

Native Microsoft Visual Studio (MSVC) out-of-tree CMake build and packaging pipeline for upstream Redis, powered by [`auto-win-msvc`](https://github.com/SamuelMarks/auto-win-msvc) and `cdd-c-transform`.

## Architecture

`redis-windows` compiles pristine upstream Redis **100% out-of-tree** with zero diff/patch files and zero mutations to the upstream source checkout:

1. **AST/CST Lowering (`auto_win_msvc_transform_sources`)**: Lowers C99/C11/GNU constructs (packed structs, VLAs, mixed designated/positional initializers, LLP64 module API pointer casts, `WORD`/`_sptr` identifier collisions, and IEEE-754 `0.0 / 0.0` constants) into `${CMAKE_BINARY_DIR}/transformed`.
2. **POSIX Compatibility (`auto-win-msvc`)**: Supplies native Windows implementations for `epoll`, virtual dense POSIX socket/pipe file descriptors, `dlopen`/`dlsym` `.dll` Redis module loading, `_SH_DENYNO` shared-read server log files, and directory `fsync`.
3. **Out-of-Tree Verification**: Runs protocol, Lua (`EVAL` / `EVALSHA` / `EVAL_RO`), dynamic `.dll` module loading (`MODULE LOAD`), RDB/AOF persistence, upstream Tcl tests, and a `test_upstream_immutability` gate verifying `git -C "${REDIS_SOURCE_DIR}" status --porcelain` remains empty.

## Building & Testing

### Host Build (macOS / Linux)

```bash
cmake -S . -B build_host \
  -DREDIS_SOURCE_DIR=/path/to/redis \
  -DBUILD_TESTING=ON
cmake --build build_host -j4
ctest --test-dir build_host --output-on-failure
```

### Native Windows (MSVC)

```cmd
cmake -G "Visual Studio 18 2026" -A x64 -S . -B build ^
  -DREDIS_SOURCE_DIR=C:\path\to\redis ^
  -DBUILD_TESTING=ON
cmake --build build --config Release -j4
ctest --test-dir build -C Release --output-on-failure
```

### Automated Local Build Script (Windows)

```cmd
.\build-and-release.bat unstable --local-only
```

## License

Licensed under either of:

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or <https://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or <https://opensource.org/licenses/MIT>)

at your option.
