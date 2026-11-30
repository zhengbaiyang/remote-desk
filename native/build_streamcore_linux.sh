#!/usr/bin/env bash
set -euo pipefail

CLEAN=0
for arg in "$@"; do
    case "${arg}" in
        --clean)
            CLEAN=1
            ;;
        *)
            echo "Unknown argument: ${arg}" >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_DIR="${ROOT_DIR}/src/RemoteDesk.StreamCore"
BUILD_DIR="${SRC_DIR}/build-linux"
OUT_NATIVE_DIR="${ROOT_DIR}/src/RemoteDesk.Linux/Native"

resolve_third_party_dir() {
    if [[ -n "${THIRD_PARTY_DIR:-}" ]] && \
       [[ -f "${THIRD_PARTY_DIR}/moonlight-common-c/CMakeLists.txt" ]] && \
       [[ -f "${THIRD_PARTY_DIR}/opus/CMakeLists.txt" ]]; then
        printf '%s\n' "$(cd "${THIRD_PARTY_DIR}" && pwd)"
        return 0
    fi

    if [[ -f "${ROOT_DIR}/third_party/moonlight-common-c/CMakeLists.txt" ]] && \
       [[ -f "${ROOT_DIR}/third_party/opus/CMakeLists.txt" ]]; then
        printf '%s\n' "${ROOT_DIR}/third_party"
        return 0
    fi

    if command -v git >/dev/null 2>&1; then
        local common_dir
        if common_dir="$(git -C "${ROOT_DIR}" rev-parse --git-common-dir 2>/dev/null)"; then
            if [[ "${common_dir}" != /* ]]; then
                common_dir="$(cd "${ROOT_DIR}/${common_dir}" && pwd)"
            fi
            local common_third_party="${common_dir}/../third_party"
            if [[ -f "${common_third_party}/moonlight-common-c/CMakeLists.txt" ]] && \
               [[ -f "${common_third_party}/opus/CMakeLists.txt" ]]; then
                printf '%s\n' "$(cd "${common_third_party}" && pwd)"
                return 0
            fi
        fi
    fi

    echo "ERROR: Could not locate third_party/moonlight-common-c and third_party/opus." >&2
    echo "Run native/fetch_deps.sh or set THIRD_PARTY_DIR=/path/to/third_party." >&2
    return 1
}

RESOLVED_THIRD_PARTY_DIR="$(resolve_third_party_dir)"
echo "Using THIRD_PARTY_DIR=${RESOLVED_THIRD_PARTY_DIR}"

if [[ "${CLEAN}" -eq 1 && -d "${BUILD_DIR}" ]]; then
    rm -rf "${BUILD_DIR}"
fi
mkdir -p "${BUILD_DIR}" "${OUT_NATIVE_DIR}"

if command -v ninja >/dev/null 2>&1; then
    GENERATOR="Ninja"
else
    GENERATOR="Unix Makefiles"
fi

cmake -S "${SRC_DIR}" -B "${BUILD_DIR}" -G "${GENERATOR}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DRD_THIRD_PARTY_DIR="${RESOLVED_THIRD_PARTY_DIR}"

JOBS="$(nproc 2>/dev/null || echo 4)"
cmake --build "${BUILD_DIR}" --target RemoteDesk.StreamCore streamcore_smoke_test -j "${JOBS}"

BUILT_SO="${BUILD_DIR}/libRemoteDesk.StreamCore.so"
if [[ ! -f "${BUILT_SO}" ]]; then
    echo "ERROR: Expected built shared library missing: ${BUILT_SO}" >&2
    exit 1
fi

cp -f "${BUILT_SO}" "${OUT_NATIVE_DIR}/libRemoteDesk.StreamCore.so"
echo "Copied ${BUILT_SO} -> ${OUT_NATIVE_DIR}/libRemoteDesk.StreamCore.so"

echo "=== Exported rd_* symbols ==="
nm -D --defined-only "${OUT_NATIVE_DIR}/libRemoteDesk.StreamCore.so" | grep -E ' [Tt] rd_' || true

echo "=== Running streamcore_smoke_test ==="
"${BUILD_DIR}/streamcore_smoke_test" "${OUT_NATIVE_DIR}/libRemoteDesk.StreamCore.so"
