#!/usr/bin/env bash
set -euo pipefail

MIRROR_PREFIX="${1:-${MIRROR_PREFIX:-}}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
THIRD_PARTY_DIR="${ROOT_DIR}/third_party"

mkdir -p "${THIRD_PARTY_DIR}"

format_git_url() {
    local url="$1"
    if [[ -z "${MIRROR_PREFIX}" ]]; then
        printf '%s\n' "${url}"
    else
        printf '%s/%s\n' "${MIRROR_PREFIX%/}" "${url}"
    fi
}

ML_DIR="${THIRD_PARTY_DIR}/moonlight-common-c"
if [[ ! -f "${ML_DIR}/CMakeLists.txt" ]]; then
    rm -rf "${ML_DIR}"
    git clone --recursive --depth 1 "$(format_git_url "https://github.com/moonlight-stream/moonlight-common-c.git")" "${ML_DIR}"
fi

OPUS_DIR="${THIRD_PARTY_DIR}/opus"
if [[ ! -f "${OPUS_DIR}/CMakeLists.txt" ]]; then
    rm -rf "${OPUS_DIR}"
    git clone --branch v1.5.2 --depth 1 "$(format_git_url "https://github.com/xiph/opus.git")" "${OPUS_DIR}"
fi

echo "Native dependencies ready under ${THIRD_PARTY_DIR}"
