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

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERROR: build_streamcore_macos.sh must be run on macOS." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_DIR="${ROOT_DIR}/src/RemoteDesk.StreamCore"
BUILD_DIR="${SRC_DIR}/build/macos"
OUT_DIR="${ROOT_DIR}/native/out/macos-universal"
OUT_DYLIB="${OUT_DIR}/libRemoteDesk.StreamCore.dylib"
MIN_MACOS="13.0"
SDK_PATH="$(xcrun --show-sdk-path)"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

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

    echo "Dependencies not found locally; fetching via native/fetch_deps.sh..." >&2
    bash "${SCRIPT_DIR}/fetch_deps.sh" >&2
    printf '%s\n' "${ROOT_DIR}/third_party"
}

RESOLVED_THIRD_PARTY_DIR="$(resolve_third_party_dir)"
ML_DIR="${RESOLVED_THIRD_PARTY_DIR}/moonlight-common-c"
OPUS_DIR="${RESOLVED_THIRD_PARTY_DIR}/opus"

echo "Using THIRD_PARTY_DIR=${RESOLVED_THIRD_PARTY_DIR}"
echo "Using SDK=${SDK_PATH} (min macOS ${MIN_MACOS}, jobs=${JOBS})"

if [[ "${CLEAN}" -eq 1 && -d "${BUILD_DIR}" ]]; then
    rm -rf "${BUILD_DIR}"
fi
mkdir -p "${BUILD_DIR}" "${OUT_DIR}"

# Extract portable C source file lists from Opus .mk manifests
extract_mk_sources() {
    local mk_file="$1"
    shift
    python3 - "${mk_file}" "$@" <<'PY'
import re, sys
mk_path = sys.argv[1]
wanted = set(sys.argv[2:])
with open(mk_path, "r", encoding="utf-8") as f:
    raw = f.read()
raw = re.sub(r"\\\r?\n", " ", raw)
for line in raw.splitlines():
    if "=" not in line:
        continue
    k, v = line.split("=", 1)
    k = k.strip()
    if k in wanted:
        for item in v.split():
            if item.endswith(".c"):
                print(item)
PY
}

OPUS_REL_SRCS=()
while IFS= read -r rel; do [[ -n "${rel}" ]] && OPUS_REL_SRCS+=("${rel}"); done < <(
    extract_mk_sources "${OPUS_DIR}/opus_sources.mk" OPUS_SOURCES OPUS_SOURCES_FLOAT
    extract_mk_sources "${OPUS_DIR}/celt_sources.mk" CELT_SOURCES
    extract_mk_sources "${OPUS_DIR}/silk_sources.mk" SILK_SOURCES SILK_SOURCES_FLOAT
)

ENET_SRCS=(
    "${ML_DIR}/enet/callbacks.c"
    "${ML_DIR}/enet/compress.c"
    "${ML_DIR}/enet/host.c"
    "${ML_DIR}/enet/list.c"
    "${ML_DIR}/enet/packet.c"
    "${ML_DIR}/enet/peer.c"
    "${ML_DIR}/enet/protocol.c"
    "${ML_DIR}/enet/unix.c"
)

ML_SRCS=()
for f in "${ML_DIR}/src"/*.c; do
    if [[ "$(basename "${f}")" == "PlatformCrypto.c" ]]; then
        continue
    fi
    ML_SRCS+=("${f}")
done
ML_SRCS+=(
    "${SRC_DIR}/PlatformCryptoApple.c"
    "${ML_DIR}/nanors/rs.c"
    "${ML_DIR}/nanors/deps/obl/oblas_common.c"
    "${ML_DIR}/nanors/deps/obl/oblas_lite.c"
)

# Helper to compile a batch of source files in parallel
compile_parallel() {
    local max_jobs="${JOBS}"
    local running=0
    local pids=()
    local cmd_count=$#
    local idx=0
    while [[ ${idx} -lt ${cmd_count} ]]; do
        local cmd="$1"
        shift
        idx=$((idx + 1))
        bash -c "${cmd}" &
        pids+=($!)
        running=$((running + 1))
        if [[ ${running} -ge ${max_jobs} ]]; then
            wait "${pids[0]}"
            pids=("${pids[@]:1}")
            running=$((running - 1))
        fi
    done
    for pid in "${pids[@]}"; do
        wait "${pid}"
    done
}

build_arch() {
    local ARCH="$1"
    local ADIR="${BUILD_DIR}/${ARCH}"
    local ENET_OBJ_DIR="${ADIR}/obj/enet"
    local ML_OBJ_DIR="${ADIR}/obj/ml"
    local OPUS_OBJ_DIR="${ADIR}/obj/opus"
    local CORE_OBJ_DIR="${ADIR}/obj/core"
    mkdir -p "${ENET_OBJ_DIR}" "${ML_OBJ_DIR}" "${OPUS_OBJ_DIR}" "${CORE_OBJ_DIR}"

    local COMMON_ARCH_FLAGS="-arch ${ARCH} -mmacosx-version-min=${MIN_MACOS} -isysroot ${SDK_PATH} -O2 -fPIC -fvisibility=hidden"

    echo "=== Building ${ARCH}: enet ==="
    local ENET_OBJS=()
    local CMDS=()
    for src in "${ENET_SRCS[@]}"; do
        local base
        base="$(basename "${src}" .c)"
        local obj="${ENET_OBJ_DIR}/${base}.o"
        ENET_OBJS+=("${obj}")
        if [[ ! -f "${obj}" || "${src}" -nt "${obj}" ]]; then
            CMDS+=("clang ${COMMON_ARCH_FLAGS} -std=c11 -DHAS_FCNTL=1 -DHAS_IOCTL=1 -DHAS_POLL=1 -DHAS_GETADDRINFO=1 -DHAS_GETNAMEINFO=1 -DHAS_INET_PTON=1 -DHAS_INET_NTOP=1 -DHAS_MSGHDR_FLAGS=1 -DHAS_SOCKLEN_T=1 -I'${ML_DIR}/enet/include' -c '${src}' -o '${obj}'")
        fi
    done
    if [[ ${#CMDS[@]} -gt 0 ]]; then
        compile_parallel "${CMDS[@]}"
    fi
    ar rcs "${ADIR}/libenet.a" "${ENET_OBJS[@]}"

    echo "=== Building ${ARCH}: moonlight-common-c + PlatformCryptoApple ==="
    local ML_OBJS=()
    CMDS=()
    for src in "${ML_SRCS[@]}"; do
        local base
        base="$(basename "${src}" .c)"
        local obj="${ML_OBJ_DIR}/${base}.o"
        ML_OBJS+=("${obj}")
        if [[ ! -f "${obj}" || "${src}" -nt "${obj}" ]]; then
            CMDS+=("clang ${COMMON_ARCH_FLAGS} -std=c11 -DNDEBUG -DHAS_SOCKLEN_T -Wno-unused-parameter -I'${ML_DIR}/src' -I'${ML_DIR}/enet/include' -I'${ML_DIR}/nanors' -I'${ML_DIR}/nanors/deps' -I'${ML_DIR}/nanors/deps/obl' -c '${src}' -o '${obj}'")
        fi
    done
    if [[ ${#CMDS[@]} -gt 0 ]]; then
        compile_parallel "${CMDS[@]}"
    fi
    ar rcs "${ADIR}/libmoonlight_core.a" "${ML_OBJS[@]}"

    echo "=== Building ${ARCH}: opus v1.5.2 (${#OPUS_REL_SRCS[@]} sources) ==="
    local OPUS_OBJS=()
    CMDS=()
    for rel in "${OPUS_REL_SRCS[@]}"; do
        local src="${OPUS_DIR}/${rel}"
        local flat="${rel//\//_}"
        local obj="${OPUS_OBJ_DIR}/${flat%.c}.o"
        OPUS_OBJS+=("${obj}")
        if [[ ! -f "${obj}" || "${src}" -nt "${obj}" ]]; then
            CMDS+=("clang ${COMMON_ARCH_FLAGS} -std=c99 -DOPUS_BUILD -DHAVE_LRINTF -DHAVE_LRINT -DVAR_ARRAYS -DENABLE_HARDENING -DDISABLE_DEBUG_FLOAT -DPACKAGE_VERSION='\"1.5.2\"' -Wno-unused-parameter -I'${OPUS_DIR}/include' -I'${OPUS_DIR}' -I'${OPUS_DIR}/celt' -I'${OPUS_DIR}/silk' -I'${OPUS_DIR}/silk/float' -I'${OPUS_DIR}/dnn' -c '${src}' -o '${obj}'")
        fi
    done
    if [[ ${#CMDS[@]} -gt 0 ]]; then
        compile_parallel "${CMDS[@]}"
    fi
    ar rcs "${ADIR}/libopus.a" "${OPUS_OBJS[@]}"

    echo "=== Building ${ARCH}: RemoteDesk.StreamCore Apple backend ==="
    local CORE_INCLUDES="-I'${SRC_DIR}' -I'${ML_DIR}/src' -I'${OPUS_DIR}/include'"
    local CORE_CXX_FLAGS="${COMMON_ARCH_FLAGS} -std=c++17 -fvisibility-inlines-hidden -Wall -Wextra -Wno-unused-parameter -DRD_STREAMCORE_EXPORTS"

    CMDS=(
        "clang++ ${CORE_CXX_FLAGS} -ObjC++ -fobjc-arc ${CORE_INCLUDES} -c '${SRC_DIR}/apple_video_decoder.mm' -o '${CORE_OBJ_DIR}/apple_video_decoder.o'"
        "clang++ ${CORE_CXX_FLAGS} -ObjC++ -fobjc-arc ${CORE_INCLUDES} -c '${SRC_DIR}/apple_audio_coreaudio.mm' -o '${CORE_OBJ_DIR}/apple_audio_coreaudio.o'"
        "clang++ ${CORE_CXX_FLAGS} ${CORE_INCLUDES} -c '${SRC_DIR}/stream_core.cpp' -o '${CORE_OBJ_DIR}/stream_core.o'"
    )
    compile_parallel "${CMDS[@]}"

    echo "=== Linking ${ARCH}: libRemoteDesk.StreamCore.dylib ==="
    clang++ \
        -arch "${ARCH}" \
        -mmacosx-version-min="${MIN_MACOS}" \
        -isysroot "${SDK_PATH}" \
        -dynamiclib \
        -install_name "@rpath/libRemoteDesk.StreamCore.dylib" \
        -Wl,-exported_symbol,_rd_\* \
        "${CORE_OBJ_DIR}/stream_core.o" \
        "${CORE_OBJ_DIR}/apple_video_decoder.o" \
        "${CORE_OBJ_DIR}/apple_audio_coreaudio.o" \
        "${ADIR}/libmoonlight_core.a" \
        "${ADIR}/libenet.a" \
        "${ADIR}/libopus.a" \
        -framework VideoToolbox \
        -framework CoreMedia \
        -framework CoreVideo \
        -framework CoreFoundation \
        -framework Foundation \
        -framework AudioToolbox \
        -framework Security \
        -lpthread \
        -lm \
        -o "${ADIR}/libRemoteDesk.StreamCore.dylib"
}

build_arch "arm64"
build_arch "x86_64"

echo "=== Creating Universal2 dylib ==="
lipo -create \
    "${BUILD_DIR}/arm64/libRemoteDesk.StreamCore.dylib" \
    "${BUILD_DIR}/x86_64/libRemoteDesk.StreamCore.dylib" \
    -output "${OUT_DYLIB}"

codesign --force --sign - "${OUT_DYLIB}"

echo "=== lipo -info ==="
lipo -info "${OUT_DYLIB}"

echo "=== otool -L ==="
otool -L "${OUT_DYLIB}"

echo "=== Exported rd_* symbols ==="
nm -gU "${OUT_DYLIB}" | grep -E ' _rd_' || true

echo "=== Building & running streamcore_smoke_test ==="
HOST_ARCH="$(uname -m)"
SMOKE_BIN="${BUILD_DIR}/streamcore_smoke_test"
clang++ \
    -arch "${HOST_ARCH}" \
    -mmacosx-version-min="${MIN_MACOS}" \
    -isysroot "${SDK_PATH}" \
    -std=c++17 \
    -O2 \
    -I"${SRC_DIR}" \
    "${SRC_DIR}/streamcore_smoke_test.cpp" \
    -o "${SMOKE_BIN}"

"${SMOKE_BIN}" "${OUT_DYLIB}"
echo "SUCCESS: Universal2 StreamCore ready at ${OUT_DYLIB}"
