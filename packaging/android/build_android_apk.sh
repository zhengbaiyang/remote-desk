#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ANDROID_DIR="$REPO_ROOT/src/RemoteDesk.Android"

VERSION=""
SKIP_DEPS=false
SKIP_EASYTIER=false
SKIP_TESTS=false
OUTPUT_DIR="$REPO_ROOT/dist/android"

usage() {
  cat <<'EOF'
Build and package RemoteDesk Android arm64 APK.

Usage:
  packaging/android/build_android_apk.sh [options]

Options:
  --version <ver>      Override app version (default: src/RemoteDesk/RemoteDesk.csproj)
  --skip-deps          Skip running native/fetch_deps.sh
  --skip-easytier      Skip running native/build_easytier_android.sh
  --skip-tests         Skip running Gradle unit tests (testDebugUnitTest)
  --output-dir <dir>   Output directory for .apk and .sha256 (default: dist/android)
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "Error: --version requires a value" >&2; exit 1; }
      VERSION="$2"
      shift 2
      ;;
    --skip-deps)
      SKIP_DEPS=true
      shift
      ;;
    --skip-easytier)
      SKIP_EASYTIER=true
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=true
      shift
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || { echo "Error: --output-dir requires a directory" >&2; exit 1; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  CSPROJ_PATH="$REPO_ROOT/src/RemoteDesk/RemoteDesk.csproj"
  if [[ -f "$CSPROJ_PATH" ]]; then
    VER_MATCHES="$(sed -n 's/.*<Version>\([^<]*\)<\/Version>.*/\1/p' "$CSPROJ_PATH")"
    VERSION="$(head -n 1 <<< "$VER_MATCHES" | tr -d '[:space:]\r')"
  fi
  if [[ -z "$VERSION" ]]; then
    VERSION="2.2.2"
  fi
fi

VERSION="${VERSION#v}"
if [[ -z "$VERSION" || ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)*([._-][0-9A-Za-z._-]+)?$ ]]; then
  echo "Error: invalid version '$VERSION'." >&2
  exit 1
fi

if [[ ! -d "$ANDROID_DIR" ]]; then
  echo "Error: Android project directory not found at $ANDROID_DIR" >&2
  exit 1
fi

# Resolve Android SDK path if not already set
if [[ -z "${ANDROID_HOME:-}" && -n "${ANDROID_SDK_ROOT:-}" ]]; then
  export ANDROID_HOME="$ANDROID_SDK_ROOT"
fi
if [[ -z "${ANDROID_HOME:-}" ]]; then
  for candidate in "$HOME/Android/Sdk" "$HOME/Library/Android/sdk" "/usr/local/lib/android/sdk"; do
    if [[ -d "$candidate" ]]; then
      export ANDROID_HOME="$candidate"
      break
    fi
  done
fi
if [[ -n "${ANDROID_HOME:-}" && -z "${ANDROID_SDK_ROOT:-}" ]]; then
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
fi

echo "[build-android] RemoteDesk Android arm64 Build (version: $VERSION)"

# 1. Fetch native third-party dependencies (moonlight-common-c, opus)
if [[ "$SKIP_DEPS" == false ]]; then
  FETCH_DEPS_SCRIPT="$REPO_ROOT/native/fetch_deps.sh"
  [[ -f "$FETCH_DEPS_SCRIPT" ]] || { echo "Error: $FETCH_DEPS_SCRIPT not found." >&2; exit 1; }
  echo "[build-android] Fetching native third-party dependencies..."
  bash "$FETCH_DEPS_SCRIPT"
fi

# 2. Build EasyTier FFI shared library for arm64-v8a
EASYTIER_SO="$ANDROID_DIR/app/src/main/jniLibs/arm64-v8a/libeasytier_ffi.so"
if [[ "$SKIP_EASYTIER" == false ]]; then
  EASYTIER_SCRIPT="$REPO_ROOT/native/build_easytier_android.sh"
  [[ -f "$EASYTIER_SCRIPT" ]] || { echo "Error: $EASYTIER_SCRIPT not found." >&2; exit 1; }
  echo "[build-android] Building libeasytier_ffi.so for aarch64-linux-android..."
  bash "$EASYTIER_SCRIPT"
fi

if [[ ! -f "$EASYTIER_SO" ]]; then
  echo "Error: required native library not found: $EASYTIER_SO (omit --skip-easytier to build it)" >&2
  exit 1
fi

# 3. Select Gradle runner (prefer ./gradlew when wrapper jar exists, else gradle from PATH)
if [[ -x "$ANDROID_DIR/gradlew" && -f "$ANDROID_DIR/gradle/wrapper/gradle-wrapper.jar" ]]; then
  GRADLE_CMD="./gradlew"
elif command -v gradle >/dev/null 2>&1; then
  GRADLE_CMD="gradle"
else
  echo "Error: neither ./gradlew (with gradle-wrapper.jar) nor 'gradle' found in PATH." >&2
  exit 1
fi
echo "[build-android] Using Gradle command: $GRADLE_CMD"

# 4. Run unit tests and build signed release APK
pushd "$ANDROID_DIR" >/dev/null
if [[ "$SKIP_TESTS" == false ]]; then
  echo "[build-android] Running JVM unit tests (testDebugUnitTest)..."
  "$GRADLE_CMD" --no-daemon testDebugUnitTest "-PREMOTEDESK_VERSION=$VERSION"
fi

echo "[build-android] Building release APK (assembleRelease)..."
"$GRADLE_CMD" --no-daemon assembleRelease "-PREMOTEDESK_VERSION=$VERSION"
popd >/dev/null

# 5. Locate and verify built APK
RELEASE_APK_DIR="$ANDROID_DIR/app/build/outputs/apk/release"
BUILT_APK="$RELEASE_APK_DIR/app-release.apk"
if [[ ! -f "$BUILT_APK" ]]; then
  APK_CANDIDATES="$(find "$RELEASE_APK_DIR" -maxdepth 2 -type f -name '*.apk' ! -name '*-unsigned.apk' || true)"
  BUILT_APK="$(head -n 1 <<< "$APK_CANDIDATES")"
fi
if [[ -z "$BUILT_APK" || ! -f "$BUILT_APK" ]]; then
  echo "Error: signed release APK not found in $RELEASE_APK_DIR" >&2
  ls -la "$RELEASE_APK_DIR" >&2 || true
  exit 1
fi

echo "[build-android] Verifying native libraries inside $BUILT_APK..."
APK_LISTING=""
if command -v unzip >/dev/null 2>&1; then
  APK_LISTING="$(unzip -l "$BUILT_APK")"
elif command -v python3 >/dev/null 2>&1; then
  APK_LISTING="$(python3 -m zipfile -l "$BUILT_APK")"
else
  echo "Error: neither 'unzip' nor 'python3' available to inspect APK contents." >&2
  exit 1
fi

for required_so in \
  "lib/arm64-v8a/libRemoteDesk.StreamCore.so" \
  "lib/arm64-v8a/libeasytier_ffi.so"; do
  if ! grep -q "$required_so" <<<"$APK_LISTING"; then
    echo "Error: missing $required_so inside $BUILT_APK" >&2
    echo "$APK_LISTING" >&2
    exit 1
  fi
  echo "  [apk] verified $required_so"
done

# Verify APK signature if apksigner is available
APKSIGNER_BIN="$(command -v apksigner || true)"
if [[ -z "$APKSIGNER_BIN" && -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME/build-tools" ]]; then
  APKSIGNER_BIN="$(find "$ANDROID_HOME/build-tools" -maxdepth 2 -type f -name 'apksigner' | sort -V | tail -n 1 || true)"
fi
if [[ -n "$APKSIGNER_BIN" ]]; then
  echo "[build-android] Verifying APK signature via $APKSIGNER_BIN..."
  "$APKSIGNER_BIN" verify --print-certs "$BUILT_APK"
else
  echo "[build-android] Note: apksigner not found on PATH; skipping signature verification."
fi

# 6. Copy to dist/android and write SHA-256 checksums
mkdir -p "$OUTPUT_DIR"
APK_FILENAME="RemoteDesk-${VERSION}-android-arm64-preview.apk"
APK_PATH="$OUTPUT_DIR/$APK_FILENAME"
cp -f "$BUILT_APK" "$APK_PATH"

echo "[build-android] Generating SHA-256 checksums..."
(
  cd "$OUTPUT_DIR"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$APK_FILENAME" > "$APK_FILENAME.sha256"
    sha256sum "$APK_FILENAME" > SHA256SUMS.txt
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$APK_FILENAME" > "$APK_FILENAME.sha256"
    shasum -a 256 "$APK_FILENAME" > SHA256SUMS.txt
  else
    echo "Error: neither sha256sum nor shasum found." >&2
    exit 1
  fi
)

echo
echo "[build-android] Done:"
echo "  APK:    $APK_PATH"
echo "  SHA256: $APK_PATH.sha256"
echo "  SUMS:   $OUTPUT_DIR/SHA256SUMS.txt"
