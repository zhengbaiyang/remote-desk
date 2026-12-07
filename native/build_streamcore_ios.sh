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
Build RemoteDesk.StreamCore static library for iOS (arm64) using Xcode toolchain.

Usage:
  native/build_streamcore_ios.sh [--clean]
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
    echo "ERROR: build_streamcore_ios.sh must be run on macOS." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_DIR="${ROOT_DIR}/src/RemoteDesk.StreamCore"
BUILD_DIR="${SRC_DIR}/build/ios"
OUT_DIR="${ROOT_DIR}/native/out/ios-arm64"
OUT_LIB="${OUT_DIR}/libRemoteDesk.StreamCore.a"
MIN_IOS="${MIN_IOS:-16.0}"
ARCH="arm64"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG_BIN="$(xcrun --sdk iphoneos --find clang)"
CLANGXX_BIN="$(xcrun --sdk iphoneos --find clang++)"
AR_BIN="$(xcrun --sdk iphoneos --find ar)"
LIBTOOL_BIN="$(xcrun --sdk iphoneos --find libtool)"
LIPO_BIN="$(xcrun --sdk iphoneos --find lipo)"
NM_BIN="$(xcrun --sdk iphoneos --find nm)"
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
echo "Using iphoneos SDK=${SDK_PATH} (arch=${ARCH}, min iOS ${MIN_IOS}, jobs=${JOBS})"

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

ADIR="${BUILD_DIR}/${ARCH}"
ENET_OBJ_DIR="${ADIR}/obj/enet"
ML_OBJ_DIR="${ADIR}/obj/ml"
OPUS_OBJ_DIR="${ADIR}/obj/opus"
CORE_OBJ_DIR="${ADIR}/obj/core"
mkdir -p "${ENET_OBJ_DIR}" "${ML_OBJ_DIR}" "${OPUS_OBJ_DIR}" "${CORE_OBJ_DIR}"

COMMON_ARCH_FLAGS="-arch ${ARCH} -mios-version-min=${MIN_IOS} -isysroot '${SDK_PATH}' -O2 -fPIC -fvisibility=hidden"

echo "=== Building iOS ${ARCH}: enet ==="
ENET_OBJS=()
CMDS=()
for src in "${ENET_SRCS[@]}"; do
    base="$(basename "${src}" .c)"
    obj="${ENET_OBJ_DIR}/${base}.o"
    ENET_OBJS+=("${obj}")
    if [[ ! -f "${obj}" || "${src}" -nt "${obj}" ]]; then
        CMDS+=("'${CLANG_BIN}' ${COMMON_ARCH_FLAGS} -std=c11 -DHAS_FCNTL=1 -DHAS_IOCTL=1 -DHAS_POLL=1 -DHAS_GETADDRINFO=1 -DHAS_GETNAMEINFO=1 -DHAS_INET_PTON=1 -DHAS_INET_NTOP=1 -DHAS_MSGHDR_FLAGS=1 -DHAS_SOCKLEN_T=1 -I'${ML_DIR}/enet/include' -c '${src}' -o '${obj}'")
    fi
done
if [[ ${#CMDS[@]} -gt 0 ]]; then
    compile_parallel "${CMDS[@]}"
fi
"${AR_BIN}" rcs "${ADIR}/libenet.a" "${ENET_OBJS[@]}"

echo "=== Building iOS ${ARCH}: moonlight-common-c + PlatformCryptoApple + nanors ==="
ML_OBJS=()
CMDS=()
for src in "${ML_SRCS[@]}"; do
    base="$(basename "${src}" .c)"
    obj="${ML_OBJ_DIR}/${base}.o"
    ML_OBJS+=("${obj}")
    if [[ ! -f "${obj}" || "${src}" -nt "${obj}" ]]; then
        CMDS+=("'${CLANG_BIN}' ${COMMON_ARCH_FLAGS} -std=c11 -DNDEBUG -DHAS_SOCKLEN_T -Wno-unused-parameter -I'${ML_DIR}/src' -I'${ML_DIR}/enet/include' -I'${ML_DIR}/nanors' -I'${ML_DIR}/nanors/deps' -I'${ML_DIR}/nanors/deps/obl' -c '${src}' -o '${obj}'")
    fi
done
if [[ ${#CMDS[@]} -gt 0 ]]; then
    compile_parallel "${CMDS[@]}"
fi
"${AR_BIN}" rcs "${ADIR}/libmoonlight_core.a" "${ML_OBJS[@]}"

echo "=== Building iOS ${ARCH}: opus v1.5.2 (${#OPUS_REL_SRCS[@]} sources) ==="
OPUS_OBJS=()
CMDS=()
for rel in "${OPUS_REL_SRCS[@]}"; do
    src="${OPUS_DIR}/${rel}"
    flat="${rel//\//_}"
    obj="${OPUS_OBJ_DIR}/${flat%.c}.o"
    OPUS_OBJS+=("${obj}")
    if [[ ! -f "${obj}" || "${src}" -nt "${obj}" ]]; then
        CMDS+=("'${CLANG_BIN}' ${COMMON_ARCH_FLAGS} -std=c99 -DOPUS_BUILD -DHAVE_LRINTF -DHAVE_LRINT -DVAR_ARRAYS -DENABLE_HARDENING -DDISABLE_DEBUG_FLOAT -DPACKAGE_VERSION='\"1.5.2\"' -Wno-unused-parameter -I'${OPUS_DIR}/include' -I'${OPUS_DIR}' -I'${OPUS_DIR}/celt' -I'${OPUS_DIR}/silk' -I'${OPUS_DIR}/silk/float' -I'${OPUS_DIR}/dnn' -c '${src}' -o '${obj}'")
    fi
done
if [[ ${#CMDS[@]} -gt 0 ]]; then
    compile_parallel "${CMDS[@]}"
fi
"${AR_BIN}" rcs "${ADIR}/libopus.a" "${OPUS_OBJS[@]}"

echo "=== Building iOS ${ARCH}: RemoteDesk.StreamCore Apple backend ==="
CORE_INCLUDES="-I'${SRC_DIR}' -I'${ML_DIR}/src' -I'${OPUS_DIR}/include'"
CORE_CXX_FLAGS="${COMMON_ARCH_FLAGS} -std=c++17 -fvisibility-inlines-hidden -Wall -Wextra -Wno-unused-parameter -DRD_STREAMCORE_EXPORTS"

CMDS=(
    "'${CLANGXX_BIN}' ${CORE_CXX_FLAGS} -ObjC++ -fobjc-arc ${CORE_INCLUDES} -c '${SRC_DIR}/apple_video_decoder.mm' -o '${CORE_OBJ_DIR}/apple_video_decoder.o'"
    "'${CLANGXX_BIN}' ${CORE_CXX_FLAGS} -ObjC++ -fobjc-arc ${CORE_INCLUDES} -c '${SRC_DIR}/apple_audio_coreaudio.mm' -o '${CORE_OBJ_DIR}/apple_audio_coreaudio.o'"
    "'${CLANGXX_BIN}' ${CORE_CXX_FLAGS} ${CORE_INCLUDES} -c '${SRC_DIR}/stream_core.cpp' -o '${CORE_OBJ_DIR}/stream_core.o'"
)
compile_parallel "${CMDS[@]}"

echo "=== Archiving ${OUT_LIB} ==="
rm -f "${OUT_LIB}"
"${LIBTOOL_BIN}" -static -o "${OUT_LIB}" \
    "${CORE_OBJ_DIR}/stream_core.o" \
    "${CORE_OBJ_DIR}/apple_video_decoder.o" \
    "${CORE_OBJ_DIR}/apple_audio_coreaudio.o" \
    "${ADIR}/libmoonlight_core.a" \
    "${ADIR}/libenet.a" \
    "${ADIR}/libopus.a"

echo "=== lipo -info ==="
LIPO_OUT="$("${LIPO_BIN}" -info "${OUT_LIB}")"
echo "${LIPO_OUT}"
if [[ "${LIPO_OUT}" != *"arm64"* ]]; then
    echo "ERROR: ${OUT_LIB} is not arm64." >&2
    exit 1
fi

echo "=== Verifying exported rd_* symbols ==="
NM_OUT="$("${NM_BIN}" -gU "${OUT_LIB}")"
grep -E ' _rd_' <<< "${NM_OUT}" || true

REQUIRED_SYMBOLS=(
    _rd_stream_query_supported_codecs
    _rd_stream_start
    _rd_stream_stop
    _rd_stream_resize
    _rd_stream_set_audio_muted
    _rd_stream_set_sharpening
    _rd_input_mouse_position
    _rd_input_mouse_move
    _rd_input_mouse_button
    _rd_input_scroll_v
    _rd_input_scroll_h
    _rd_input_key_event
    _rd_input_utf8_text
    _rd_input_send_hotkey
    _rd_stream_set_frame_callback
    _rd_stream_copy_latest_frame
    _rd_stream_acquire_latest_pixel_buffer
)

for sym in "${REQUIRED_SYMBOLS[@]}"; do
    if ! grep -Eq "(^|[[:space:]])${sym}\$" <<< "${NM_OUT}"; then
        echo "ERROR: Missing expected symbol ${sym} in ${OUT_LIB}" >&2
        exit 1
    fi
done

echo "SUCCESS: iOS arm64 StreamCore static library ready at ${OUT_LIB}"
