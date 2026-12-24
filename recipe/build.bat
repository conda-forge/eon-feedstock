@echo on

:: conda-forge/eon-feedstock#15: enable IN-TREE Fortran on win-64 (not skip it).
:: Strategy (see https://rgoswami.me/posts/windows-compat-sci-cpp/):
::   - C++/Python/torch/metatomic: MSVC (conda-forge default win-64 compilers)
::   - In-tree Fortran pots (EAM/GAGAFE/CuH2 etc.): compiler('fortran') — currently
::     conda-forge win ships llvm-flang; C++/link stay MSVC (cl.exe / link.exe)
::   - Archiver: MUST be MSVC lib.exe. Enabling fortran pulls flang which otherwise
::     selects llvm-ar; MSVC link then fails with LNK1107 on .a files (libptlrpc etc.)
::   - MinGW-built xtb: generate MSVC import lib from DLL exports (ABI boundary)
::   - Stack: meson sets /STACK:16777216 for MSVC link (Windows 1 MB default overflows
::     legacy Fortran stack arrays; Linux default is 8 MB)
:: readcon-core 0.20, minimage, and linkcell are one rust staticlib. readcon-db
:: is a cdylib. prepare_expanded_sources.py applies wrap diff_files, which a
:: populated target_directory does not.

set "CARGO_HOME=%SRC_DIR%\.cargo-home"
:: Meson reads native Rust libraries from target\release; the rust
:: activation's CARGO_BUILD_TARGET moves them under target\<triple>.
set "CARGO_BUILD_TARGET="
:: rgpot parses native-static-libs into link flags; keep escapes out.
set "CARGO_TERM_COLOR=never"
if not exist "%CARGO_HOME%" mkdir "%CARGO_HOME%"
python "%RECIPE_DIR%\prepare_expanded_sources.py"
if errorlevel 1 exit 1

pushd "%SRC_DIR%\client\rust\eon-rust-abi"
cargo-bundle-licenses --format yaml --output "%SRC_DIR%\readcon-THIRDPARTY.yml"
if errorlevel 1 (popd & exit 1)
popd
pushd "%SRC_DIR%\subprojects\readcon-db"
cargo-bundle-licenses --format yaml --output "%SRC_DIR%\readcon-db-THIRDPARTY.yml"
if errorlevel 1 (popd & exit 1)
popd
pushd "%SRC_DIR%\subprojects\rginstanton"
cargo-bundle-licenses --format yaml --output "%SRC_DIR%\rginstanton-THIRDPARTY.yml"
if errorlevel 1 (popd & exit 1)
popd

set "PKG_CONFIG_PATH=%LIBRARY_LIB%\pkgconfig;%PKG_CONFIG_PATH%"
set "LIB=%LIBRARY_LIB%;%LIB%"
set "INCLUDE=%LIBRARY_INC%;%INCLUDE%"

:: Remove wrap files so meson does not fetch sources already expanded above.
del /q subprojects\xtb.wrap 2>nul
del /q subprojects\vesin.wrap 2>nul
del /q subprojects\rgpot.wrap 2>nul
del /q subprojects\readcon-core.wrap 2>nul
del /q subprojects\readcon-db.wrap 2>nul
del /q subprojects\minimage.wrap 2>nul
del /q subprojects\linkcell.wrap 2>nul
del /q subprojects\rginstanton.wrap 2>nul

:: Generate MSVC-compatible import library from MinGW-built xtb DLL
set "XTB_DLL_NAME="
for %%F in ("%LIBRARY_BIN%\libxtb-*.dll") do (
    if not defined XTB_DLL_NAME set "XTB_DLL_NAME=%%~nxF"
)
if not defined XTB_DLL_NAME (
    if exist "%LIBRARY_BIN%\libxtb.dll" (
        set "XTB_DLL_NAME=libxtb.dll"
    ) else (
        echo ERROR: Cannot find xtb DLL in %LIBRARY_BIN%
        exit 1
    )
)
dumpbin /EXPORTS "%LIBRARY_BIN%\%XTB_DLL_NAME%" > xtb_exports.txt
echo LIBRARY %XTB_DLL_NAME% > xtb.def
echo EXPORTS >> xtb.def
for /f "skip=19 tokens=4" %%A in (xtb_exports.txt) do (
    if not "%%A"=="" echo     %%A >> xtb.def
)
lib /DEF:xtb.def /OUT:"%LIBRARY_LIB%\xtb.lib" /MACHINE:X64
if errorlevel 1 exit 1

set "PYTHONPATH=%SP_DIR%;%PYTHONPATH%"

:: Keep C/C++/link on MSVC even though compiler('fortran') injects flang/llvm-ar.
:: Without this, meson archives with llvm-ar and final MSVC link fails (LNK1107).
set "CC=cl.exe"
set "CXX=cl.exe"
set "AR=lib"
set "ARFLAGS="
set "NM=dumpbin"
set "RANLIB=:"
:: Prefer MSVC link over lld-link from the flang/clang activation.
where link >nul 2>&1
if errorlevel 1 (
    echo ERROR: MSVC link.exe not on PATH; vsenv/activation missing
    exit 1
)

:: flang/clang activation injects GNU -Wl,defaultlib:.../clang_rt.builtins-*.lib
:: into LDFLAGS. Meson 1.12 feeds LDFLAGS into the cl.exe sanity check, which
:: then dies with D8021 (invalid numeric argument /Wl,...). Clear GNU LDFLAGS
:: and expose the builtins import lib via MSVC LIBPATH instead.
for /d %%D in ("%BUILD_PREFIX%\lib\clang\*" "%LIBRARY_PREFIX%\lib\clang\*") do (
    if exist "%%D\lib\windows\clang_rt.builtins-x86_64.lib" (
        set "LIB=%%D\lib\windows;%LIB%"
        echo Using clang_rt builtins LIBPATH: %%D\lib\windows
    )
)
set "LDFLAGS="
echo Cleared GNU LDFLAGS for cl.exe sanity check

:: flang_rt import libs live under clang resource dir; MSVC link needs LIBPATH
:: (LNK1104: cannot open file 'flang_rt.runtime.dynamic.lib' otherwise).
set "FLANG_RT_DIR="
for /f "delims=" %%R in ('flang -print-resource-dir 2^>nul') do set "FLANG_RT_DIR=%%R\lib\x86_64-pc-windows-msvc"
if defined FLANG_RT_DIR (
    if exist "%FLANG_RT_DIR%\flang_rt.runtime.dynamic.lib" (
        set "LIB=%FLANG_RT_DIR%;%LIB%"
        echo Using flang_rt LIBPATH: %FLANG_RT_DIR%
    )
)
if not defined FLANG_RT_DIR (
    for /d %%D in ("%LIBRARY_PREFIX%\lib\clang\*") do (
        if exist "%%D\lib\x86_64-pc-windows-msvc\flang_rt.runtime.dynamic.lib" (
            set "LIB=%%D\lib\x86_64-pc-windows-msvc;%LIB%"
            echo Using flang_rt LIBPATH: %%D\lib\x86_64-pc-windows-msvc
        )
    )
)

:: Cap'n Proto /FI is in the 3.6.0 tree (msvc_capnp_guard.h, after project()).
:: Do not put /FI in CXXFLAGS:
:: Meson applies CXXFLAGS to the cl.exe sanity check; /FID:/... (drive letter)
:: makes Meson 1.12 report "Compiler cl.exe cannot compile programs."
set "CXXFLAGS=%CXXFLAGS% /DNOMINMAX /DWIN32_LEAN_AND_MEAN"

:: Pin C/C++/AR to MSVC so flang activation cannot select llvm-ar or clang-cl.
> "%SRC_DIR%\native-msvc.ini" (
  echo [binaries]
  echo c = 'cl.exe'
  echo cpp = 'cl.exe'
  echo ar = 'lib'
)
echo Using CC=%CC% CXX=%CXX% AR=%AR%
where cl.exe

:: MSVC import-lib name aliases for meson find_library.
:: conda-forge libmetatensor ships Library/lib/metatensor.dll.lib (not metatensor.lib /
:: libmetatensor.lib). libmetatensor-torch / libmetatomic-torch ship bare *.lib names.
:: eOn client/meson.build Windows fallback looks for libmetatensor / libmetatensor_torch /
:: libmetatomic_torch (see _ms_lib = is_windows ? 'lib' : ''). Mirror those names so the
:: fallback (and bare find_library) can succeed when pkg-config/cmake miss.
if exist "%LIBRARY_LIB%\metatensor.dll.lib" (
    if not exist "%LIBRARY_LIB%\metatensor.lib" copy /Y "%LIBRARY_LIB%\metatensor.dll.lib" "%LIBRARY_LIB%\metatensor.lib" >nul
    if not exist "%LIBRARY_LIB%\libmetatensor.lib" copy /Y "%LIBRARY_LIB%\metatensor.dll.lib" "%LIBRARY_LIB%\libmetatensor.lib" >nul
)
if exist "%LIBRARY_LIB%\metatensor_torch.lib" (
    if not exist "%LIBRARY_LIB%\libmetatensor_torch.lib" copy /Y "%LIBRARY_LIB%\metatensor_torch.lib" "%LIBRARY_LIB%\libmetatensor_torch.lib" >nul
)
if exist "%LIBRARY_LIB%\metatomic_torch.lib" (
    if not exist "%LIBRARY_LIB%\libmetatomic_torch.lib" copy /Y "%LIBRARY_LIB%\metatomic_torch.lib" "%LIBRARY_LIB%\libmetatomic_torch.lib" >nul
)

:: flang lives in the build prefix and installs FortranDecimal.lib there.
:: Meson finds it through flang, then MSVC link looks only on LIB.
:: FortranDecimal.lib lives in %BUILD_PREFIX%\Library\lib.
if exist "%BUILD_PREFIX%\Library\lib\FortranDecimal.lib" (
    set "LIB=%BUILD_PREFIX%\Library\lib;%LIB%"
    echo Using flang FortranDecimal LIBPATH: %BUILD_PREFIX%\Library\lib
)

:: In-tree Fortran ON including CuH2 (issue #15). Static default-library; MSVC AR above.
:: Meson treats flang as Clang and hands flang C diagnostic flags.
:: flang 22 rejects those flags, so drop them from flang's check arguments.
python "%RECIPE_DIR%\meson_flang_check_args.py"
if errorlevel 1 exit 1

meson setup -Dpython.install_env=prefix ^
    --native-file="%SRC_DIR%\native-msvc.ini" ^
    --force-fallback-for=nlohmann_json ^
    --prefix="%PREFIX%" ^
    --default-library=static ^
    -Dwith_metatomic=True ^
    -Dwith_xtb=True ^
    -Dwith_serve=True ^
    -Dwith_fortran=true ^
    -Dwith_cuh2=true ^
    -Dwith_rginstanton=true ^
    -Dpip_metatomic=False ^
    -Dtorch_path="%LIBRARY_PREFIX%" ^
    --pkg-config-path="%LIBRARY_LIB%\pkgconfig" ^
    --cmake-prefix-path="%LIBRARY_PREFIX%" ^
    --buildtype=release ^
    build
if errorlevel 1 (
    echo ===== meson-logs\meson-log.txt =====
    if exist build\meson-logs\meson-log.txt type build\meson-logs\meson-log.txt
    exit 1
)

meson compile -C build -v
if errorlevel 1 exit 1

meson install -C build
if errorlevel 1 exit 1

:: readcon-db.dll is installed into libdir. Put a copy on PATH next to the client.
for %%F in ("%PREFIX%\lib\readcon_db.dll" "%LIBRARY_LIB%\readcon_db.dll" "%PREFIX%\Library\lib\readcon_db.dll") do (
    if exist "%%~F" (
        if exist "%LIBRARY_BIN%" copy /Y "%%~F" "%LIBRARY_BIN%\" >nul
        if exist "%PREFIX%\bin" copy /Y "%%~F" "%PREFIX%\bin\" >nul
        if exist "%PREFIX%\Scripts" copy /Y "%%~F" "%PREFIX%\Scripts\" >nul
    )
)
