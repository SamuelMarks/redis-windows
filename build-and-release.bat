@echo off
setlocal EnableDelayedExpansion

if "%~1"=="" (
    echo Usage: %0 ^<tag^> [project] [--local-only] [--hash ^<git-hash^>] [--msvc ^<version^>]
    echo Example: %0 unstable redis
    echo Example: %0 8.0.0 valkey --local-only
    echo Example: %0 8.0.0 redis --hash a1b2c3d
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

echo =======================================================
echo Building %PROJECT% for Windows at tag: %TAG%
echo =======================================================

:: Clean and prepare work directory
if exist "%WORK_DIR%" rmdir /s /q "%WORK_DIR%"
mkdir "%WORK_DIR%"
cd /d "%WORK_DIR%"

echo [1/5] Fetching %PROJECT%...
if /i "%PROJECT%"=="redis" (
    set REPO_URL=https://github.com/redis/redis.git
) else (
    set REPO_URL=https://github.com/valkey-io/valkey.git
)

if not "%GIT_HASH%"=="" (
    echo Fetching full repository to checkout hash: %GIT_HASH%
    git clone %REPO_URL% "%SRC_DIR%"
    if errorlevel 1 (
        echo Failed to clone %PROJECT%
        exit /b 1
    )
    cd /d "%SRC_DIR%"
    git checkout %GIT_HASH%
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
    cd /d "%SRC_DIR%"
)

echo [2/5] Applying overlay and patches...
xcopy /E /I /Y "%REPO_DIR%overlay\*" . >nul

for %%f in ("%REPO_DIR%patches\*.patch") do (
    git apply --ignore-whitespace --reject "%%f"
    if errorlevel 1 (
        echo Failed to apply patch %%f
        exit /b 1
    )
)

echo Configuring CMake...
if "!MSVC_VER!"=="2022" (
    cmake -G "Visual Studio 17 2022" -A x64 -B build -S cmake
) else if "!MSVC_VER!"=="2026" (
    cmake -G "Visual Studio 18 2026" -A x64 -B build -S cmake
) else (
    :: Try MSVC 2026 first, fallback to MSVC 2022 if not available
    cmake -G "Visual Studio 18 2026" -A x64 -B build -S cmake
    if errorlevel 1 (
        cmake -G "Visual Studio 17 2022" -A x64 -B build -S cmake
    )
)
if errorlevel 1 (
    cmake -B build -S cmake
    if errorlevel 1 (
       echo CMake configuration failed.
       exit /b 1
    )
)

echo Building %PROJECT%...
cmake --build build --config Release
if errorlevel 1 (
    echo Build failed.
    exit /b 1
)

echo Packaging...
cd build
cpack -G WIX -C Release
cpack -G NSIS -C Release
cpack -G ZIP -C Release
cd ..

echo [3/5] Running Tests (CTest)...
cd build
ctest -C Release --output-on-failure
if errorlevel 1 (
    echo CTest failed.
    exit /b 1
)
cd ..

echo Tests passed successfully.

if "!LOCAL_ONLY!"=="1" (
    echo.
    echo --local-only flag provided. Skipping git tag, push, and GitHub release.
    echo Done! Build and tests completed successfully.
    exit /b 0
)

echo [4/5] Pushing new git tag...
cd /d "%REPO_DIR%"

:: Delete old tag and releases locally and remotely
echo Deleting old tag and release if they exist...
git tag -d %TAG% >nul 2>&1
git push origin --delete %TAG% >nul 2>&1
gh release delete %TAG% --cleanup-tag -y >nul 2>&1

echo Tagging repository with %TAG%...
git tag %TAG%
git push origin %TAG%
if errorlevel 1 (
    echo Failed to push tag to origin.
    exit /b 1
)

echo [5/5] Creating GitHub release...
:: Remove test-prefixed and helper binaries before gathering assets
del /s /q "%SRC_DIR%\build\*test*.exe" >nul 2>&1
del /s /q "%SRC_DIR%\build\test*.exe" >nul 2>&1
del /s /q "%SRC_DIR%\build\win_kill.exe" >nul 2>&1
del /s /q "%SRC_DIR%\build\uname.exe" >nul 2>&1

:: Gather all files to upload
set ASSETS="%SRC_DIR%\build\*.msi" "%SRC_DIR%\build\*.zip" "%SRC_DIR%\build\*!PROJECT!*.exe" "%SRC_DIR%\build\Release\*!PROJECT!*.exe" "%SRC_DIR%\build\bin\Release\*!PROJECT!*.exe"
:: If single config generator was used, Release won't exist.
if exist "%SRC_DIR%\build\!PROJECT!-server.exe" set ASSETS="%SRC_DIR%\build\*.msi" "%SRC_DIR%\build\*.zip" "%SRC_DIR%\build\*!PROJECT!*.exe" "%SRC_DIR%\build\bin\*!PROJECT!*.exe"

gh release create %TAG% %ASSETS% --title "%PROJECT% %TAG% for Windows" --notes "Automated local build of %PROJECT% %TAG% for Windows"

if errorlevel 1 (
    echo Failed to create GitHub release.
    exit /b 1
)

echo Done! Release %TAG% published successfully.
