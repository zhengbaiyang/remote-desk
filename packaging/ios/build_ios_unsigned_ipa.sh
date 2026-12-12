#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

VERSION=""
BUILD_NUMBER=""
BUNDLE_ID="com.remotedesk.ios"
SKIP_NATIVE=false
CONFIGURATION="Release"
BUILD_DIR="$REPO_ROOT/build/ios"
OUTPUT_DIR="$REPO_ROOT/dist/ios"

usage() {
  cat <<'EOF'
Build RemoteDesk unsigned iOS arm64 .ipa (AltStore / SideStore / Sideloadly / TrollStore compatible).

Usage:
  packaging/ios/build_ios_unsigned_ipa.sh [options]

Options:
  --version <ver>        Override app version (default: src/RemoteDesk/RemoteDesk.csproj)
  --build-number <num>   Override CFBundleVersion (default: same as --version)
  --bundle-id <id>       Override CFBundleIdentifier (default: com.remotedesk.ios)
  --skip-native          Skip running native/build_streamcore_ios.sh and native/build_easytier_ios.sh
  --configuration <cfg>  Xcode build configuration (default: Release)
  --build-dir <dir>      Intermediate Xcode project/build directory (default: build/ios)
  --output-dir <dir>     Output directory for .ipa and .sha256 (default: dist/ios)
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "Error: --version requires a value" >&2; exit 1; }
      VERSION="$2"
      shift 2
      ;;
    --build-number)
      [[ $# -ge 2 ]] || { echo "Error: --build-number requires a value" >&2; exit 1; }
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --bundle-id)
      [[ $# -ge 2 ]] || { echo "Error: --bundle-id requires a value" >&2; exit 1; }
      BUNDLE_ID="$2"
      shift 2
      ;;
    --skip-native)
      SKIP_NATIVE=true
      shift
      ;;
    --configuration)
      [[ $# -ge 2 ]] || { echo "Error: --configuration requires a value" >&2; exit 1; }
      CONFIGURATION="$2"
      shift 2
      ;;
    --build-dir)
      [[ $# -ge 2 ]] || { echo "Error: --build-dir requires a directory" >&2; exit 1; }
      BUILD_DIR="$2"
      shift 2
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

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: build_ios_unsigned_ipa.sh must be run on macOS." >&2
  exit 1
fi

REQUIRED_CMDS=(xcodebuild python3 sips plutil lipo nm otool zip shasum)
for cmd in "${REQUIRED_CMDS[@]}"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required macOS command '$cmd' not found." >&2
    exit 1
  fi
done

if [[ -z "$VERSION" ]]; then
  CSPROJ_PATH="$REPO_ROOT/src/RemoteDesk/RemoteDesk.csproj"
  if [[ -f "$CSPROJ_PATH" ]]; then
    VERSION_MATCHES="$(sed -n 's/.*<Version>\([^<]*\)<\/Version>.*/\1/p' "$CSPROJ_PATH")"
    VERSION="$(head -n 1 <<< "$VERSION_MATCHES" | tr -d '[:space:]\r')"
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
if [[ -z "$BUILD_NUMBER" ]]; then
  BUILD_NUMBER="$VERSION"
fi

ICON_PNG="$REPO_ROOT/src/RemoteDesk/Assets/remotedesk.png"
if [[ ! -f "$ICON_PNG" ]]; then
  echo "Error: source icon not found at $ICON_PNG." >&2
  exit 1
fi

IOS_SOURCES_DIR="$REPO_ROOT/src/RemoteDesk.iOS/Sources"
if [[ ! -d "$IOS_SOURCES_DIR" ]]; then
  echo "Error: iOS Swift sources directory not found at $IOS_SOURCES_DIR." >&2
  exit 1
fi

GENERATOR_SCRIPT="$SCRIPT_DIR/generate_xcodeproj.py"
if [[ ! -f "$GENERATOR_SCRIPT" ]]; then
  echo "Error: generator script not found at $GENERATOR_SCRIPT." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "$WORK_DIR"
  exit "$rc"
}
trap cleanup EXIT

echo "[build-ios] RemoteDesk Unsigned iOS arm64 Build (version: $VERSION, bundle-id: $BUNDLE_ID)"

# 1. Build or locate iOS arm64 static libraries
NATIVE_OUT_DIR="$REPO_ROOT/native/out/ios-arm64"
STREAMCORE_LIB="$NATIVE_OUT_DIR/libRemoteDesk.StreamCore.a"
EASYTIER_LIB="$NATIVE_OUT_DIR/libeasytier_ffi.a"

if [[ "$SKIP_NATIVE" == false ]]; then
  STREAMCORE_SCRIPT="$REPO_ROOT/native/build_streamcore_ios.sh"
  EASYTIER_SCRIPT="$REPO_ROOT/native/build_easytier_ios.sh"
  [[ -f "$STREAMCORE_SCRIPT" ]] || { echo "Error: $STREAMCORE_SCRIPT not found." >&2; exit 1; }
  [[ -f "$EASYTIER_SCRIPT" ]] || { echo "Error: $EASYTIER_SCRIPT not found." >&2; exit 1; }

  echo "[build-ios] Building libRemoteDesk.StreamCore.a for iphoneos arm64..."
  bash "$STREAMCORE_SCRIPT"

  echo "[build-ios] Building libeasytier_ffi.a for aarch64-apple-ios..."
  bash "$EASYTIER_SCRIPT"
fi

for lib in "$STREAMCORE_LIB" "$EASYTIER_LIB"; do
  if [[ ! -f "$lib" ]]; then
    echo "Error: required static library not found: $lib (omit --skip-native to build it)" >&2
    exit 1
  fi
  lib_info="$(lipo -info "$lib")"
  echo "  [lipo] $(basename "$lib"): $lib_info"
  if ! grep -qw "arm64" <<<"$lib_info"; then
    echo "Error: $lib does not contain arm64 slice: $lib_info" >&2
    exit 1
  fi
done

# 2. Generate iOS AppIcon asset catalog PNGs via sips
APPICON_DIR="$BUILD_DIR/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$APPICON_DIR"
echo "[build-ios] Generating iOS AppIcon PNGs from src/RemoteDesk/Assets/remotedesk.png..."
for px in 20 29 40 58 60 76 80 87 120 152 167 180 1024; do
  sips -z "$px" "$px" "$ICON_PNG" --out "$APPICON_DIR/icon_${px}x${px}.png" >/dev/null
done

# 3. Generate RemoteDeskIOS.xcodeproj and rendered Info.plist
echo "[build-ios] Generating Xcode project at $BUILD_DIR/RemoteDeskIOS.xcodeproj..."
python3 "$GENERATOR_SCRIPT" \
  --repo-root "$REPO_ROOT" \
  --output-dir "$BUILD_DIR" \
  --bundle-id "$BUNDLE_ID" \
  --version "$VERSION" \
  --build-number "$BUILD_NUMBER"

plutil -lint "$BUILD_DIR/Info.plist" >/dev/null

# 4. Build unsigned iphoneos arm64 RemoteDesk.app via xcodebuild
DERIVED_DATA_DIR="$BUILD_DIR/DerivedData"
XCODEPROJ_PATH="$BUILD_DIR/RemoteDeskIOS.xcodeproj"

echo "[build-ios] Building RemoteDeskIOS ($CONFIGURATION, iphoneos, arm64, unsigned)..."
xcodebuild \
  -project "$XCODEPROJ_PATH" \
  -scheme RemoteDeskIOS \
  -configuration "$CONFIGURATION" \
  -sdk iphoneos \
  -arch arm64 \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

BUILT_APP="$DERIVED_DATA_DIR/Build/Products/${CONFIGURATION}-iphoneos/RemoteDesk.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "Error: expected built app bundle not found at $BUILT_APP" >&2
  exit 1
fi

APP_BINARY="$BUILT_APP/RemoteDesk"
if [[ ! -f "$APP_BINARY" ]]; then
  echo "Error: app executable not found at $APP_BINARY" >&2
  exit 1
fi

# 5. Verify Mach-O arm64 slice, exported symbols, plist, and zero .appex / NetworkExtension
echo "[build-ios] Verifying arm64 Mach-O binary..."
BIN_LIPO="$(lipo -info "$APP_BINARY")"
echo "  [lipo] RemoteDesk: $BIN_LIPO"
if ! grep -qw "arm64" <<<"$BIN_LIPO"; then
  echo "Error: RemoteDesk binary is missing arm64 slice: $BIN_LIPO" >&2
  exit 1
fi

echo "[build-ios] Verifying no non-system dynamic library dependencies..."
OTOOL_OUT="$(otool -L "$APP_BINARY")"
if grep -q "libRemoteDesk.StreamCore.dylib" <<< "$OTOOL_OUT"; then
  echo "Error: RemoteDesk unexpectedly references libRemoteDesk.StreamCore.dylib" >&2
  exit 1
fi

echo "[build-ios] Verifying exported StreamCore (rd_*) and EasyTier FFI symbols..."
NM_OUT="$WORK_DIR/nm_exported.txt"
nm -gU "$APP_BINARY" > "$NM_OUT"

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
  _parse_config
  _run_network_instance
  _retain_network_instance
  _collect_network_infos
  _get_error_msg
  _free_string
)

MISSING_SYMBOLS=()
for sym in "${REQUIRED_SYMBOLS[@]}"; do
  if ! grep -Eq "(^|[[:space:]])${sym}\$" "$NM_OUT"; then
    MISSING_SYMBOLS+=("$sym")
  fi
done

if [[ ${#MISSING_SYMBOLS[@]} -gt 0 ]]; then
  echo "Error: missing exported symbols in $APP_BINARY:" >&2
  printf '  - %s\n' "${MISSING_SYMBOLS[@]}" >&2
  exit 1
fi
echo "  [nm] Verified ${#REQUIRED_SYMBOLS[@]} required exported C ABI symbols."

echo "[build-ios] Verifying Info.plist and absence of .appex / NetworkExtension..."
plutil -lint "$BUILT_APP/Info.plist" >/dev/null

APPEX_FOUND="$(find "$BUILT_APP" -iname '*.appex' -print)"
if [[ -n "$APPEX_FOUND" ]]; then
  echo "Error: unexpected .appex plugin bundle(s) found in unsigned app:" >&2
  echo "$APPEX_FOUND" >&2
  exit 1
fi

INFO_PLIST_XML="$(plutil -convert xml1 -o - "$BUILT_APP/Info.plist")"
if grep -qi "networkextension" <<< "$INFO_PLIST_XML"; then
  echo "Error: forbidden NetworkExtension entry found in $BUILT_APP/Info.plist" >&2
  exit 1
fi

# 6. Package Payload/RemoteDesk.app into unsigned .ipa and generate SHA-256
mkdir -p "$OUTPUT_DIR"
IPA_FILENAME="RemoteDesk-${VERSION}-ios-arm64-unsigned.ipa"
IPA_PATH="$OUTPUT_DIR/$IPA_FILENAME"
rm -f "$IPA_PATH" "$IPA_PATH.sha256"

STAGE_DIR="$WORK_DIR/ipa-stage"
mkdir -p "$STAGE_DIR/Payload"
cp -R "$BUILT_APP" "$STAGE_DIR/Payload/RemoteDesk.app"
rm -rf "$STAGE_DIR/Payload/RemoteDesk.app/_CodeSignature"

echo "[build-ios] Creating $IPA_PATH..."
(
  cd "$STAGE_DIR"
  zip -qry "$IPA_PATH" Payload
)

echo "[build-ios] Generating SHA-256 checksums..."
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$IPA_FILENAME" > "$IPA_FILENAME.sha256"
  shasum -a 256 "$IPA_FILENAME" > SHA256SUMS.txt
)

echo
echo "[build-ios] Done:"
echo "  APP:    $BUILT_APP"
echo "  IPA:    $IPA_PATH"
echo "  SHA256: $IPA_PATH.sha256"
echo "  SUMS:   $OUTPUT_DIR/SHA256SUMS.txt"
