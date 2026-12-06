#!/usr/bin/env bash
set -euo pipefail

CLEAN=0
for arg in "$@"; do
    case "${arg}" in
        --clean)
            CLEAN=1
            ;;
        -h|--help)
            cat <<'EOF'
Build EasyTier (easytier-ffi) shared library for Android arm64-v8a (aarch64-linux-android, API 29+).

Environment overrides:
  EASYTIER_VERSION    Git tag/branch to fetch when cloning (default: v2.7.1)
  EASYTIER_SRC_DIR    Existing EasyTier source directory (skips git clone if present)
  EASYTIER_REPO_URL   Git repository URL (default: https://github.com/EasyTier/EasyTier.git)
  EASYTIER_FEATURES   Cargo features for easytier-ffi (default: c-abi)
  MIRROR_PREFIX       Optional URL prefix mirror for git clone
  ANDROID_API_LEVEL   Android NDK API level (default: 29)
  ANDROID_NDK_HOME    Path to Android NDK (or auto-discovered from ANDROID_NDK_ROOT / ANDROID_HOME)

Usage:
  native/build_easytier_android.sh [--clean]
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: ${arg}" >&2
            exit 2
            ;;
    esac
done

for cmd in git cargo rustup; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        echo "ERROR: Required tool '${cmd}' not found in PATH." >&2
        exit 1
    fi
done

if [[ -z "${PROTOC:-}" ]] && ! command -v protoc >/dev/null 2>&1; then
    echo "ERROR: 'protoc' is required by easytier-proto (install protobuf-compiler or set PROTOC)." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
EASYTIER_VERSION="${EASYTIER_VERSION:-v2.7.1}"
EASYTIER_REPO_URL="${EASYTIER_REPO_URL:-https://github.com/EasyTier/EasyTier.git}"
EASYTIER_FEATURES="${EASYTIER_FEATURES:-c-abi}"
ANDROID_API_LEVEL="${ANDROID_API_LEVEL:-29}"
RUST_TARGET="aarch64-linux-android"

OUT_DIR="${ROOT_DIR}/src/RemoteDesk.Android/app/src/main/jniLibs/arm64-v8a"
OUT_LIB="${OUT_DIR}/libeasytier_ffi.so"

resolve_ndk_dir() {
    local candidate=""
    for candidate in "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}" "${NDK_HOME:-}"; do
        if [[ -n "${candidate}" && -d "${candidate}/toolchains/llvm/prebuilt" ]]; then
            printf '%s\n' "$(cd "${candidate}" && pwd)"
            return 0
        fi
    done

    local sdk_root=""
    for sdk_root in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "${HOME}/Android/Sdk" "${HOME}/Library/Android/sdk" "/usr/local/lib/android/sdk"; do
        if [[ -n "${sdk_root}" && -d "${sdk_root}/ndk" ]]; then
            local latest=""
            latest="$(find "${sdk_root}/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1 || true)"
            if [[ -n "${latest}" && -d "${latest}/toolchains/llvm/prebuilt" ]]; then
                printf '%s\n' "${latest}"
                return 0
            fi
        fi
    done

    return 1
}

NDK_DIR="$(resolve_ndk_dir || true)"
if [[ -z "${NDK_DIR}" ]]; then
    echo "ERROR: Could not locate Android NDK. Set ANDROID_NDK_HOME or ANDROID_HOME." >&2
    exit 1
fi

TOOLCHAIN_BIN=""
for host_tag in linux-x86_64 darwin-arm64 darwin-x86_64; do
    if [[ -d "${NDK_DIR}/toolchains/llvm/prebuilt/${host_tag}/bin" ]]; then
        TOOLCHAIN_BIN="${NDK_DIR}/toolchains/llvm/prebuilt/${host_tag}/bin"
        break
    fi
done

if [[ -z "${TOOLCHAIN_BIN}" ]]; then
    echo "ERROR: Could not locate LLVM prebuilt bin directory under ${NDK_DIR}/toolchains/llvm/prebuilt." >&2
    exit 1
fi

NDK_SYSROOT="$(dirname "${TOOLCHAIN_BIN}")/sysroot"
if [[ ! -d "${NDK_SYSROOT}/usr/include" ]]; then
    echo "ERROR: Android NDK sysroot headers not found at ${NDK_SYSROOT}/usr/include" >&2
    exit 1
fi

CLANG_BIN="${TOOLCHAIN_BIN}/aarch64-linux-android${ANDROID_API_LEVEL}-clang"
CLANGXX_BIN="${TOOLCHAIN_BIN}/aarch64-linux-android${ANDROID_API_LEVEL}-clang++"
AR_BIN="${TOOLCHAIN_BIN}/llvm-ar"
RANLIB_BIN="${TOOLCHAIN_BIN}/llvm-ranlib"

if [[ ! -x "${CLANG_BIN}" ]]; then
    echo "ERROR: NDK clang wrapper not found at ${CLANG_BIN}" >&2
    exit 1
fi
if [[ ! -x "${AR_BIN}" ]]; then
    echo "ERROR: NDK llvm-ar not found at ${AR_BIN}" >&2
    exit 1
fi

format_git_url() {
    local url="$1"
    if [[ -z "${MIRROR_PREFIX:-}" ]]; then
        printf '%s\n' "${url}"
    else
        printf '%s/%s\n' "${MIRROR_PREFIX%/}" "${url}"
    fi
}

resolve_easytier_src() {
    if [[ -n "${EASYTIER_SRC_DIR:-}" ]]; then
        if [[ ! -f "${EASYTIER_SRC_DIR}/easytier-contrib/easytier-ffi/Cargo.toml" ]]; then
            echo "ERROR: EASYTIER_SRC_DIR='${EASYTIER_SRC_DIR}' does not contain easytier-contrib/easytier-ffi/Cargo.toml" >&2
            exit 1
        fi
        printf '%s\n' "$(cd "${EASYTIER_SRC_DIR}" && pwd)"
        return 0
    fi

    local default_src="${ROOT_DIR}/third_party/easytier-${EASYTIER_VERSION}"
    if [[ ! -f "${default_src}/easytier-contrib/easytier-ffi/Cargo.toml" ]]; then
        mkdir -p "${ROOT_DIR}/third_party"
        rm -rf "${default_src}"
        echo "Fetching EasyTier (${EASYTIER_VERSION}) into ${default_src}..." >&2
        git clone --branch "${EASYTIER_VERSION}" --depth 1 "$(format_git_url "${EASYTIER_REPO_URL}")" "${default_src}" >&2
    fi
    printf '%s\n' "${default_src}"
}

SRC_DIR="$(resolve_easytier_src)"
echo "Using EasyTier source: ${SRC_DIR} (version=${EASYTIER_VERSION}, features=${EASYTIER_FEATURES})"
echo "Using Android NDK: ${NDK_DIR} (API ${ANDROID_API_LEVEL}, target=${RUST_TARGET})"

if [[ "${CLEAN}" -eq 1 ]]; then
    rm -f "${OUT_LIB}"
    (
        cd "${SRC_DIR}"
        cargo clean -p easytier-ffi --target "${RUST_TARGET}" --release || true
    )
fi

mkdir -p "${OUT_DIR}"

export CC_aarch64_linux_android="${CLANG_BIN}"
export CXX_aarch64_linux_android="${CLANGXX_BIN}"
export AR_aarch64_linux_android="${AR_BIN}"
if [[ -x "${RANLIB_BIN}" ]]; then
    export RANLIB_aarch64_linux_android="${RANLIB_BIN}"
fi
export TARGET_CC="${CLANG_BIN}"
export TARGET_CXX="${CLANGXX_BIN}"
export TARGET_AR="${AR_BIN}"
if [[ -x "${RANLIB_BIN}" ]]; then
    export TARGET_RANLIB="${RANLIB_BIN}"
fi
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="${CLANG_BIN}"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_AR="${AR_BIN}"
export CARGO_PROFILE_RELEASE_STRIP="none"

# Ensure bindgen (e.g. kcp-sys) uses the Android NDK Bionic sysroot rather than host /usr/include.
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--target=aarch64-linux-android${ANDROID_API_LEVEL} --sysroot=${NDK_SYSROOT} -isystem ${NDK_SYSROOT}/usr/include/aarch64-linux-android -isystem ${NDK_SYSROOT}/usr/include"
export BINDGEN_EXTRA_CLANG_ARGS="${BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android}"

pushd "${SRC_DIR}" >/dev/null
INSTALLED_TARGETS="$(rustup target list --installed)"
if ! grep -qx "${RUST_TARGET}" <<< "${INSTALLED_TARGETS}"; then
    echo "Installing Rust target ${RUST_TARGET}..."
    rustup target add "${RUST_TARGET}"
fi

echo "=== Building easytier-ffi cdylib (${RUST_TARGET}) ==="
cargo rustc \
    --manifest-path "${SRC_DIR}/Cargo.toml" \
    --locked \
    -p easytier-ffi \
    --target "${RUST_TARGET}" \
    --release \
    --no-default-features \
    --features "${EASYTIER_FEATURES}" \
    --crate-type cdylib
popd >/dev/null

TARGET_ROOT="${CARGO_TARGET_DIR:-${SRC_DIR}/target}"
BUILT_LIB="${TARGET_ROOT}/${RUST_TARGET}/release/libeasytier_ffi.so"
if [[ ! -f "${BUILT_LIB}" ]]; then
    echo "ERROR: Expected shared library not found at ${BUILT_LIB}" >&2
    exit 1
fi

cp -f "${BUILT_LIB}" "${OUT_LIB}"

READELF_BIN=""
if [[ -x "${TOOLCHAIN_BIN}/llvm-readelf" ]]; then
    READELF_BIN="${TOOLCHAIN_BIN}/llvm-readelf"
elif command -v readelf >/dev/null 2>&1; then
    READELF_BIN="$(command -v readelf)"
else
    echo "ERROR: Neither llvm-readelf nor readelf found to verify ELF architecture." >&2
    exit 1
fi

echo "=== Verifying ELF architecture ==="
READELF_OUT="$("${READELF_BIN}" -h "${OUT_LIB}")"
grep -E "Class:|Machine:" <<< "${READELF_OUT}" || true
if ! grep -qi "AArch64" <<< "${READELF_OUT}"; then
    echo "ERROR: ${OUT_LIB} is not an AArch64 ELF binary." >&2
    exit 1
fi

NM_BIN=""
if [[ -x "${TOOLCHAIN_BIN}/llvm-nm" ]]; then
    NM_BIN="${TOOLCHAIN_BIN}/llvm-nm"
elif command -v nm >/dev/null 2>&1; then
    NM_BIN="$(command -v nm)"
else
    echo "ERROR: Neither llvm-nm nor nm found to verify exported symbols." >&2
    exit 1
fi

echo "=== Verifying exported EasyTier FFI symbols ==="
NM_OUT="$("${NM_BIN}" -D --defined-only "${OUT_LIB}")"
REQUIRED_SYMBOLS=(
    parse_config
    run_network_instance
    retain_network_instance
    collect_network_infos
    get_error_msg
    free_string
)

for sym in "${REQUIRED_SYMBOLS[@]}"; do
    if ! grep -Eq "(^|[[:space:]])${sym}(\$|@)" <<< "${NM_OUT}"; then
        echo "ERROR: Missing expected symbol ${sym} in ${OUT_LIB}" >&2
        exit 1
    fi
    echo "  verified: ${sym}"
done

echo "SUCCESS: Android arm64 EasyTier shared library ready at ${OUT_LIB}"
