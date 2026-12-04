#!/usr/bin/env bash

set -o xtrace -o nounset -o pipefail -o errexit

# eon-rust-abi (readcon-core + linkcell + minimage) and readcon-db are built
# by meson from the expanded sources. Keep the cargo home inside the work tree.
export CARGO_HOME="${SRC_DIR}/.cargo-home"
mkdir -p "${CARGO_HOME}"

# rgpot parses `--print native-static-libs` into link flags; a colour
# escape there becomes a library name (`-lc\e[0m`).
export CARGO_TERM_COLOR=never

# Meson reads native Rust archives from the Cargo release directory.
if [[ "${build_platform}" == "${target_platform}" ]]; then
    unset CARGO_BUILD_TARGET
fi

python3 "${RECIPE_DIR}/prepare_expanded_sources.py"

(
    cd client/rust/eon-rust-abi
    cargo-bundle-licenses --format yaml --output "${SRC_DIR}/readcon-THIRDPARTY.yml"
)
(
    cd subprojects/readcon-db
    cargo-bundle-licenses --format yaml --output "${SRC_DIR}/readcon-db-THIRDPARTY.yml"
)
(
    cd subprojects/rginstanton
    cargo-bundle-licenses --format yaml --output "${SRC_DIR}/rginstanton-THIRDPARTY.yml"
)

# Remove wrap files so meson does not fetch subprojects that conda already
# provided, or that prepare_expanded_sources.py laid out on disk. A populated
# subproject directory does not receive wrap diff_files; the prepare step
# applies those patches before this deletion.
rm -f subprojects/xtb.wrap
rm -f subprojects/vesin.wrap
rm -f subprojects/rgpot.wrap
rm -f subprojects/readcon-core.wrap
rm -f subprojects/readcon-db.wrap
rm -f subprojects/minimage.wrap
rm -f subprojects/linkcell.wrap
rm -f subprojects/rginstanton.wrap

export CXXFLAGS="${CXXFLAGS} -D_LIBCPP_DISABLE_AVAILABILITY"
if [[ $(uname) == "Linux" ]]; then
    # NOTE: force the linker to use the generic libtorch.so instead of
    # libtorch_cpu.so allows switching to the CUDA version at runtime
    export LDFLAGS="${LDFLAGS} -Wl,--no-as-needed,${PREFIX}/lib/libtorch.so -Wl,--as-needed"
fi

# Ensure host python can find its own site-packages (numpy)
export PYTHONPATH="${SP_DIR}:${PYTHONPATH:-}"

export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
export LIBRARY_PATH="${PREFIX}/lib:${LIBRARY_PATH:-}"
export LD_LIBRARY_PATH="${PREFIX}/lib:${LD_LIBRARY_PATH:-}"
export CPATH="${PREFIX}/include:${CPATH:-}"
export CPLUS_INCLUDE_PATH="${PREFIX}/include:${CPLUS_INCLUDE_PATH:-}"

tee native.ini <<EOF
[binaries]
python = '${PREFIX}/bin/python'
EOF

meson setup -Dpython.install_env=prefix \
    --native-file native.ini \
    --force-fallback-for=nlohmann_json \
    --pkg-config-path="${PREFIX}/lib/pkgconfig" \
    -Dwith_metatomic=True \
    -Dwith_xtb=True \
    -Dwith_serve=True \
    -Dwith_rgpot=True \
    -Dwith_rginstanton=true \
    -Dpip_metatomic=False \
    -Dtorch_path="${PREFIX}" \
    -Dcpp_link_args="${LDFLAGS}" \
    ${MESON_ARGS} build
meson compile -C build -v
meson install -C build

# macOS: force @rpath ids/loads for readcon dylibs already under $PREFIX/lib.
if [[ "$(uname)" == "Darwin" ]]; then
    fix_readcon_install_names() {
        local target="$1"
        [[ -f "${target}" && ! -L "${target}" ]] || return 0
        while IFS= read -r old; do
            [[ -z "${old}" ]] && continue
            install_name_tool -change "${old}" "@rpath/$(basename "${old}")" "${target}" 2>/dev/null || true
        done < <(otool -L "${target}" 2>/dev/null | awk '/libreadcon/ && $1 ~ /^\// {print $1}')
    }
    shopt -s nullglob
    for dylib in "${PREFIX}/lib/"libreadcon*.dylib; do
        [[ -L "${dylib}" ]] && continue
        install_name_tool -id "@rpath/$(basename "${dylib}")" "${dylib}" || true
        fix_readcon_install_names "${dylib}"
    done
    if [[ -x "${PREFIX}/bin/eonclient" ]]; then
        fix_readcon_install_names "${PREFIX}/bin/eonclient"
        install_name_tool -add_rpath "@loader_path/../lib" "${PREFIX}/bin/eonclient" 2>/dev/null || true
    fi
    shopt -u nullglob
fi
