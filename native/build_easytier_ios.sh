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
Build EasyTier (easytier-ffi) static library and C header for iOS (aarch64-apple-ios).

Environment overrides:
  EASYTIER_VERSION   Git tag/branch to fetch when cloning (default: v2.7.1)
  EASYTIER_SRC_DIR   Existing EasyTier source directory (skips git clone if present)
  EASYTIER_REPO_URL  Git repository URL (default: https://github.com/EasyTier/EasyTier.git)
  EASYTIER_FEATURES  Cargo features for easytier-ffi (default: c-abi)
  MIRROR_PREFIX      Optional URL prefix mirror for git clone
  MIN_IOS            Minimum iOS deployment target (default: 16.0)

Usage:
  native/build_easytier_ios.sh [--clean]
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: ${arg}" >&2
            exit 2
            ;;
    esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERROR: build_easytier_ios.sh must be run on macOS." >&2
    exit 1
fi

for cmd in git cargo rustup xcrun; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        echo "ERROR: Required tool '${cmd}' not found in PATH." >&2
        exit 1
    fi
done

if [[ -z "${PROTOC:-}" ]] && ! command -v protoc >/dev/null 2>&1; then
    echo "ERROR: 'protoc' is required by easytier-proto (e.g. 'brew install protobuf' or set PROTOC)." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
EASYTIER_VERSION="${EASYTIER_VERSION:-v2.7.1}"
EASYTIER_REPO_URL="${EASYTIER_REPO_URL:-https://github.com/EasyTier/EasyTier.git}"
EASYTIER_FEATURES="${EASYTIER_FEATURES:-c-abi}"
MIN_IOS="${MIN_IOS:-16.0}"
RUST_TARGET="aarch64-apple-ios"

OUT_DIR="${ROOT_DIR}/native/out/ios-arm64"
OUT_INC_DIR="${OUT_DIR}/include"
OUT_LIB="${OUT_DIR}/libeasytier_ffi.a"
OUT_HEADER="${OUT_INC_DIR}/easytier_ffi.h"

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

if [[ "${CLEAN}" -eq 1 ]]; then
    rm -f "${OUT_LIB}" "${OUT_HEADER}"
    (
        cd "${SRC_DIR}"
        cargo clean -p easytier-ffi --target "${RUST_TARGET}" --release || true
    )
fi

mkdir -p "${OUT_DIR}" "${OUT_INC_DIR}"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG_BIN="$(xcrun --sdk iphoneos --find clang)"
CLANGXX_BIN="$(xcrun --sdk iphoneos --find clang++)"
AR_BIN="$(xcrun --sdk iphoneos --find ar)"
LIPO_BIN="$(xcrun --sdk iphoneos --find lipo)"
NM_BIN="$(xcrun --sdk iphoneos --find nm)"

export SDKROOT="${SDK_PATH}"
export IPHONEOS_DEPLOYMENT_TARGET="${MIN_IOS}"
export CC_aarch64_apple_ios="${CLANG_BIN}"
export CXX_aarch64_apple_ios="${CLANGXX_BIN}"
export AR_aarch64_apple_ios="${AR_BIN}"
export CARGO_TARGET_AARCH64_APPLE_IOS_LINKER="${CLANG_BIN}"
export CARGO_PROFILE_RELEASE_STRIP="none"

echo "Using iphoneos SDK=${SDK_PATH} (min iOS ${MIN_IOS}, target=${RUST_TARGET})"

pushd "${SRC_DIR}" >/dev/null
INSTALLED_TARGETS="$(rustup target list --installed)"
if ! grep -qx "${RUST_TARGET}" <<< "${INSTALLED_TARGETS}"; then
    echo "Installing Rust target ${RUST_TARGET}..."
    rustup target add "${RUST_TARGET}"
fi

echo "=== Building easytier-ffi staticlib (${RUST_TARGET}) ==="
cargo rustc \
    --manifest-path "${SRC_DIR}/Cargo.toml" \
    --locked \
    -p easytier-ffi \
    --target "${RUST_TARGET}" \
    --release \
    --no-default-features \
    --features "${EASYTIER_FEATURES}" \
    --crate-type staticlib
popd >/dev/null

TARGET_ROOT="${CARGO_TARGET_DIR:-${SRC_DIR}/target}"
BUILT_LIB="${TARGET_ROOT}/${RUST_TARGET}/release/libeasytier_ffi.a"
if [[ ! -f "${BUILT_LIB}" ]]; then
    echo "ERROR: Expected static library not found at ${BUILT_LIB}" >&2
    exit 1
fi

cp -f "${BUILT_LIB}" "${OUT_LIB}"

cat > "${OUT_HEADER}" <<'EOF'
#ifndef EASYTIER_FFI_H
#define EASYTIER_FFI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct KeyValuePair {
    const char* key;
    const char* value;
} KeyValuePair;

int32_t parse_config(const char* cfg_str);
int32_t run_network_instance(const char* cfg_str);
int32_t retain_network_instance(const char** inst_names, uintptr_t length);
int32_t collect_network_infos(KeyValuePair* infos, uintptr_t max_length);
void get_error_msg(const char** out);
void free_string(char* s);

#ifdef __cplusplus
}
#endif

#endif /* EASYTIER_FFI_H */
EOF

echo "=== lipo -info ==="
LIPO_OUT="$("${LIPO_BIN}" -info "${OUT_LIB}")"
echo "${LIPO_OUT}"
if [[ "${LIPO_OUT}" != *"arm64"* ]]; then
    echo "ERROR: ${OUT_LIB} is not arm64." >&2
    exit 1
fi

echo "=== Verifying exported EasyTier FFI symbols ==="
NM_OUT="$("${NM_BIN}" -gU "${OUT_LIB}")"
REQUIRED_SYMBOLS=(
    _parse_config
    _run_network_instance
    _retain_network_instance
    _collect_network_infos
    _get_error_msg
    _free_string
)

for sym in "${REQUIRED_SYMBOLS[@]}"; do
    if ! grep -Eq "(^|[[:space:]])${sym}\$" <<< "${NM_OUT}"; then
        echo "ERROR: Missing expected symbol ${sym} in ${OUT_LIB}" >&2
        exit 1
    fi
    echo "  verified: ${sym}"
done

echo "SUCCESS: iOS arm64 EasyTier static library ready at ${OUT_LIB}"
echo "SUCCESS: EasyTier C ABI header written to ${OUT_HEADER}"
