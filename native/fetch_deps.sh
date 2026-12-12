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
# All custom crypto backends must match the same PlatformCrypto.h.
ML_REV="$(tr -d '[:space:]' < "${SCRIPT_DIR}/moonlight-common-c.rev")"
if [[ ! -d "${ML_DIR}/.git" ]]; then
    git init "${ML_DIR}"
    git -C "${ML_DIR}" remote add origin "$(format_git_url "https://github.com/moonlight-stream/moonlight-common-c.git")"
fi
if ! git -C "${ML_DIR}" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "${ML_DIR}" fetch --depth 1 origin "${ML_REV}"
    git -C "${ML_DIR}" checkout --detach "${ML_REV}"
fi
if [[ "$(git -C "${ML_DIR}" rev-parse HEAD)" != "${ML_REV}" ]]; then
    echo "Expected moonlight-common-c at ${ML_REV}. Check local changes in ${ML_DIR} before switching revisions." >&2
    exit 1
fi
git -C "${ML_DIR}" submodule update --init --recursive

OPUS_DIR="${THIRD_PARTY_DIR}/opus"
if [[ ! -f "${OPUS_DIR}/CMakeLists.txt" ]]; then
    rm -rf "${OPUS_DIR}"
    git clone --branch v1.5.2 --depth 1 "$(format_git_url "https://github.com/xiph/opus.git")" "${OPUS_DIR}"
fi

echo "Native dependencies ready under ${THIRD_PARTY_DIR}"
