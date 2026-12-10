@echo off
setlocal EnableDelayedExpansion

if "%~1"=="" (
    echo Usage: %0 ^<tag^> [project] [--local-only] [--hash ^<git-hash^>] [--msvc ^<version^>]
    echo Example: %0 unstable redis --local-only
    echo Example: %0 8.0.0 redis --hash f12f2a1e0f9ac47c1bbd356a95ac49b59d28012e --local-only
    exit /b 1
)

set TAG=%~1
set PROJECT=redis
set LOCAL_ONLY=0
set GIT_HASH=
set MSVC_VER=

:parse_args
shift
if "%~1"=="" goto end_parse_args
if "%~1"=="--local-only" (
    set LOCAL_ONLY=1
    goto parse_args
)
if "%~1"=="--hash" (
    set GIT_HASH=%~2
    shift
    goto parse_args
)
if "%~1"=="--msvc" (
    set MSVC_VER=%~2
    shift
    goto parse_args
)
set PROJECT=%~1
goto parse_args
:end_parse_args

set REPO_DIR=%~dp0
set WORK_DIR=%REPO_DIR%build_work
set SRC_DIR=%WORK_DIR%\%PROJECT%
set BUILD_DIR=%WORK_DIR%\build

echo =======================================================
echo Building %PROJECT% for Windows out-of-tree at tag: %TAG%
echo =======================================================

if exist "%WORK_DIR%" rmdir /s /q "%WORK_DIR%"
mkdir "%WORK_DIR%"

echo [1/4] Fetching pristine %PROJECT% upstream source...
if /i "%PROJECT%"=="redis" (
    set REPO_URL=https://github.com/redis/redis.git
) else (
    set REPO_URL=https://github.com/valkey-io/valkey.git
)

if not "%GIT_HASH%"=="" (
    git clone %REPO_URL% "%SRC_DIR%"
    if errorlevel 1 (
        echo Failed to clone %PROJECT%
        exit /b 1
    )
    git -C "%SRC_DIR%" checkout %GIT_HASH%
    if errorlevel 1 (
        echo Failed to checkout hash %GIT_HASH%
        exit /b 1
    )
) else (
    git clone --branch %TAG% --depth 1 %REPO_URL% "%SRC_DIR%"
    if errorlevel 1 (
        echo Failed to clone %PROJECT% at tag %TAG%
        exit /b 1
    )
)

echo [2/4] Configuring out-of-tree CMake...
if "!MSVC_VER!"=="2022" (
    cmake -G "Visual Studio 17 2022" -A x64 -S "%REPO_DIR%" -B "%BUILD_DIR%" -DREDIS_SOURCE_DIR="%SRC_DIR%" -DBUILD_TESTING=ON
) else if "!MSVC_VER!"=="2026" (
    cmake -G "Visual Studio 18 2026" -A x64 -S "%REPO_DIR%" -B "%BUILD_DIR%" -DREDIS_SOURCE_DIR="%SRC_DIR%" -DBUILD_TESTING=ON
) else (
    cmake -G "Visual Studio 18 2026" -A x64 -S "%REPO_DIR%" -B "%BUILD_DIR%" -DREDIS_SOURCE_DIR="%SRC_DIR%" -DBUILD_TESTING=ON
    if errorlevel 1 (
        cmake -G "Visual Studio 17 2022" -A x64 -S "%REPO_DIR%" -B "%BUILD_DIR%" -DREDIS_SOURCE_DIR="%SRC_DIR%" -DBUILD_TESTING=ON
    )
)
if errorlevel 1 (
    cmake -S "%REPO_DIR%" -B "%BUILD_DIR%" -DREDIS_SOURCE_DIR="%SRC_DIR%" -DBUILD_TESTING=ON
    if errorlevel 1 (
        echo CMake configuration failed.
        exit /b 1
    )
)

echo [3/4] Building %PROJECT%...
cmake --build "%BUILD_DIR%" --config Release -j4
if errorlevel 1 (
    echo Build failed.
    exit /b 1
)

echo Packaging...
pushd "%BUILD_DIR%"
cpack -G WIX -C Release
cpack -G NSIS -C Release
cpack -G ZIP -C Release
popd

echo [4/4] Running out-of-tree CTest suite...
ctest --test-dir "%BUILD_DIR%" -C Release --output-on-failure
if errorlevel 1 (
    echo CTest failed.
    exit /b 1
)

echo Done! Out-of-tree build and tests completed successfully.
exit /b 0
