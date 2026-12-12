#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

VERSION=""
SKIP_STREAMCORE=false
SKIP_DMG=false
STREAMCORE_DYLIB=""
OUTPUT_DIR="$REPO_ROOT/dist/macos"
SIGN_IDENTITY="${MACOS_CODESIGN_IDENTITY:--}"

usage() {
  cat <<'EOF'
Build RemoteDesk Universal2 (arm64 + x86_64) macOS .app, .dmg, .zip, and SHA-256 checksums.

Usage:
  packaging/macos/build_macos_universal.sh [options]

Options:
  --version <ver>            Override app version (default: src/RemoteDesk/RemoteDesk.csproj)
  --skip-streamcore          Skip running native/build_streamcore_macos.sh (reuse existing dylib)
  --streamcore-dylib <path>  Path to prebuilt universal2 libRemoteDesk.StreamCore.dylib
  --output-dir <dir>         Output directory (default: dist/macos)
  --sign-identity <id>       Codesign identity (default: $MACOS_CODESIGN_IDENTITY or '-' for ad-hoc)
  --skip-dmg                 Skip .dmg disk image creation (still builds .app and .zip)
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "Error: --version requires a value" >&2; exit 1; }
      VERSION="$2"
      shift 2
      ;;
    --skip-streamcore)
      SKIP_STREAMCORE=true
      shift
      ;;
    --streamcore-dylib)
      [[ $# -ge 2 ]] || { echo "Error: --streamcore-dylib requires a path" >&2; exit 1; }
      STREAMCORE_DYLIB="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || { echo "Error: --output-dir requires a directory" >&2; exit 1; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --sign-identity)
      [[ $# -ge 2 ]] || { echo "Error: --sign-identity requires a value" >&2; exit 1; }
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --skip-dmg)
      SKIP_DMG=true
      shift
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
  echo "Error: build_macos_universal.sh must be run on macOS." >&2
  exit 1
fi

REQUIRED_CMDS=(swift lipo install_name_tool otool codesign sips iconutil plutil ditto shasum)
if [[ "$SKIP_DMG" == false ]]; then
  REQUIRED_CMDS+=(hdiutil)
fi
for cmd in "${REQUIRED_CMDS[@]}"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required macOS command '$cmd' not found." >&2
    exit 1
  fi
done

if [[ -z "$VERSION" ]]; then
  CSPROJ_PATH="$REPO_ROOT/src/RemoteDesk/RemoteDesk.csproj"
  if [[ -f "$CSPROJ_PATH" ]]; then
    VERSION="$(sed -n 's/.*<Version>\([^<]*\)<\/Version>.*/\1/p' "$CSPROJ_PATH" | head -n 1 | tr -d '[:space:]\r')"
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
BUILD_NUMBER="$VERSION"

SWIFT_PKG_DIR="$REPO_ROOT/src/RemoteDesk.macOS"
if [[ ! -f "$SWIFT_PKG_DIR/Package.swift" ]]; then
  echo "Error: Swift package not found at $SWIFT_PKG_DIR/Package.swift." >&2
  exit 1
fi

ICON_PNG="$REPO_ROOT/src/RemoteDesk/Assets/remotedesk.png"
if [[ ! -f "$ICON_PNG" ]]; then
  echo "Error: source icon not found at $ICON_PNG." >&2
  exit 1
fi

INFO_PLIST_TEMPLATE="$SCRIPT_DIR/Info.plist.template"
if [[ ! -f "$INFO_PLIST_TEMPLATE" ]]; then
  echo "Error: Info.plist.template not found at $INFO_PLIST_TEMPLATE." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "$WORK_DIR"
  exit "$rc"
}
trap cleanup EXIT

verify_universal2() {
  local bin_path="$1"
  local label="$2"
  local arch_info
  arch_info="$(lipo -info "$bin_path")"
  echo "  [lipo] $label: $arch_info"
  if ! grep -qw "arm64" <<<"$arch_info" || ! grep -qw "x86_64" <<<"$arch_info"; then
    echo "Error: $label is not a universal2 (arm64 + x86_64) Mach-O binary: $arch_info" >&2
    exit 1
  fi
}

ensure_rpath() {
  local bin_path="$1"
  local rpath="$2"
  if ! otool -l "$bin_path" | grep -A 2 "cmd LC_RPATH" | grep -Fq "path $rpath "; then
    install_name_tool -add_rpath "$rpath" "$bin_path"
  fi
}

echo "[build-macos] RemoteDesk Universal2 Build (version: $VERSION)"

# 1. Build or locate universal2 libRemoteDesk.StreamCore.dylib
if [[ -n "$STREAMCORE_DYLIB" ]]; then
  if [[ ! -f "$STREAMCORE_DYLIB" ]]; then
    echo "Error: --streamcore-dylib file not found: $STREAMCORE_DYLIB" >&2
    exit 1
  fi
else
  if [[ "$SKIP_STREAMCORE" == false ]]; then
    STREAMCORE_SCRIPT="$REPO_ROOT/native/build_streamcore_macos.sh"
    if [[ ! -f "$STREAMCORE_SCRIPT" ]]; then
      echo "Error: $STREAMCORE_SCRIPT not found." >&2
      exit 1
    fi
    echo "[build-macos] Building universal2 libRemoteDesk.StreamCore.dylib..."
    bash "$STREAMCORE_SCRIPT"
  fi
  STREAMCORE_DYLIB="$REPO_ROOT/native/out/macos-universal/libRemoteDesk.StreamCore.dylib"
  if [[ ! -f "$STREAMCORE_DYLIB" ]]; then
    echo "Error: universal2 StreamCore dylib not found at $STREAMCORE_DYLIB. Omit --skip-streamcore or pass --streamcore-dylib." >&2
    exit 1
  fi
fi
verify_universal2 "$STREAMCORE_DYLIB" "libRemoteDesk.StreamCore.dylib (input)"

# 2. Build SwiftPM executables for arm64 and x86_64
ARM64_TRIPLE="arm64-apple-macosx13.0"
X64_TRIPLE="x86_64-apple-macosx13.0"

echo "[build-macos] Building SwiftPM release binaries for $ARM64_TRIPLE..."
swift build --package-path "$SWIFT_PKG_DIR" -c release --triple "$ARM64_TRIPLE"
ARM64_BIN_DIR="$(swift build --package-path "$SWIFT_PKG_DIR" -c release --triple "$ARM64_TRIPLE" --show-bin-path)"

echo "[build-macos] Building SwiftPM release binaries for $X64_TRIPLE..."
swift build --package-path "$SWIFT_PKG_DIR" -c release --triple "$X64_TRIPLE"
X64_BIN_DIR="$(swift build --package-path "$SWIFT_PKG_DIR" -c release --triple "$X64_TRIPLE" --show-bin-path)"

for exe in RemoteDeskApp remotedesk-agent; do
  if [[ ! -f "$ARM64_BIN_DIR/$exe" ]]; then
    echo "Error: missing arm64 executable $ARM64_BIN_DIR/$exe" >&2
    exit 1
  fi
  if [[ ! -f "$X64_BIN_DIR/$exe" ]]; then
    echo "Error: missing x86_64 executable $X64_BIN_DIR/$exe" >&2
    exit 1
  fi
done

# 3. Generate AppIcon.icns from remotedesk.png
echo "[build-macos] Generating AppIcon.icns from src/RemoteDesk/Assets/remotedesk.png..."
ICONSET_DIR="$WORK_DIR/AppIcon.iconset"
ICON_ICNS="$WORK_DIR/AppIcon.icns"
mkdir -p "$ICONSET_DIR"
for sz in 16 32 128 256 512; do
  sz2=$((sz * 2))
  sips -z "$sz" "$sz" "$ICON_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
  sips -z "$sz2" "$sz2" "$ICON_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$ICON_ICNS"

# 4. Assemble RemoteDesk.app bundle
mkdir -p "$OUTPUT_DIR"
APP_BUNDLE="$OUTPUT_DIR/RemoteDesk.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_FRAMEWORKS="$APP_CONTENTS/Frameworks"
APP_RESOURCES="$APP_CONTENTS/Resources"

echo "[build-macos] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_FRAMEWORKS" "$APP_RESOURCES/LaunchAgents"

# Render Info.plist from template and validate
sed \
  -e "s|__VERSION__|${VERSION}|g" \
  -e "s|__BUILD_NUMBER__|${BUILD_NUMBER}|g" \
  "$INFO_PLIST_TEMPLATE" > "$APP_CONTENTS/Info.plist"
plutil -lint "$APP_CONTENTS/Info.plist" >/dev/null

printf 'APPL????' > "$APP_CONTENTS/PkgInfo"

# Combine universal2 executables via lipo
for exe in RemoteDeskApp remotedesk-agent; do
  lipo -create "$ARM64_BIN_DIR/$exe" "$X64_BIN_DIR/$exe" -output "$APP_MACOS/$exe"
  chmod 0755 "$APP_MACOS/$exe"
  ensure_rpath "$APP_MACOS/$exe" "@executable_path/../Frameworks"
done

# Copy StreamCore dylib and ensure @rpath install name
cp "$STREAMCORE_DYLIB" "$APP_FRAMEWORKS/libRemoteDesk.StreamCore.dylib"
chmod 0755 "$APP_FRAMEWORKS/libRemoteDesk.StreamCore.dylib"
install_name_tool -id "@rpath/libRemoteDesk.StreamCore.dylib" "$APP_FRAMEWORKS/libRemoteDesk.StreamCore.dylib"

# Copy resources, icon, license, and launchd plists
cp "$ICON_ICNS" "$APP_RESOURCES/AppIcon.icns"
if [[ -f "$REPO_ROOT/LICENSE" ]]; then
  cp "$REPO_ROOT/LICENSE" "$APP_RESOURCES/LICENSE"
fi
for plist in com.remotedesk.agent.plist com.remotedesk.useragent.plist; do
  if [[ -f "$SCRIPT_DIR/$plist" ]]; then
    cp "$SCRIPT_DIR/$plist" "$APP_RESOURCES/LaunchAgents/$plist"
  fi
done

# 5. Verify universal2 architectures across all bundle binaries
echo "[build-macos] Verifying Universal2 Mach-O architectures..."
verify_universal2 "$APP_MACOS/RemoteDeskApp" "RemoteDeskApp"
verify_universal2 "$APP_MACOS/remotedesk-agent" "remotedesk-agent"
verify_universal2 "$APP_FRAMEWORKS/libRemoteDesk.StreamCore.dylib" "libRemoteDesk.StreamCore.dylib"

# 6. Code signing (ad-hoc by default, hardened runtime when real identity is provided)
echo "[build-macos] Signing RemoteDesk.app (identity: $SIGN_IDENTITY)..."
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_FRAMEWORKS/libRemoteDesk.StreamCore.dylib"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_MACOS/remotedesk-agent"
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  codesign --force --sign - "$APP_FRAMEWORKS/libRemoteDesk.StreamCore.dylib"
  codesign --force --sign - "$APP_MACOS/remotedesk-agent"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

# 7. Package .zip archive
ZIP_FILENAME="RemoteDesk-${VERSION}-macos-universal.zip"
ZIP_PATH="$OUTPUT_DIR/$ZIP_FILENAME"
rm -f "$ZIP_PATH" "$ZIP_PATH.sha256"
echo "[build-macos] Creating $ZIP_PATH..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

# 8. Package .dmg disk image with /Applications symlink
DMG_FILENAME="RemoteDesk-${VERSION}-macos-universal.dmg"
DMG_PATH="$OUTPUT_DIR/$DMG_FILENAME"
rm -f "$DMG_PATH" "$DMG_PATH.sha256"

if [[ "$SKIP_DMG" == false ]]; then
  echo "[build-macos] Creating $DMG_PATH..."
  DMG_STAGE="$WORK_DIR/dmg-stage"
  mkdir -p "$DMG_STAGE"
  ditto "$APP_BUNDLE" "$DMG_STAGE/RemoteDesk.app"
  ln -s /Applications "$DMG_STAGE/Applications"

  hdiutil create \
    -volname "RemoteDesk ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null

  if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
  fi
fi

# 9. Generate SHA-256 checksums
echo "[build-macos] Generating SHA-256 checksums..."
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$ZIP_FILENAME" > "$ZIP_FILENAME.sha256"
  if [[ "$SKIP_DMG" == false && -f "$DMG_FILENAME" ]]; then
    shasum -a 256 "$DMG_FILENAME" > "$DMG_FILENAME.sha256"
    shasum -a 256 "$DMG_FILENAME" "$ZIP_FILENAME" > SHA256SUMS.txt
  else
    shasum -a 256 "$ZIP_FILENAME" > SHA256SUMS.txt
  fi
)

echo
echo "[build-macos] Done:"
echo "  APP:    $APP_BUNDLE"
echo "  ZIP:    $ZIP_PATH"
echo "  SHA256: $ZIP_PATH.sha256"
if [[ "$SKIP_DMG" == false ]]; then
  echo "  DMG:    $DMG_PATH"
  echo "  SHA256: $DMG_PATH.sha256"
fi
echo "  SUMS:   $OUTPUT_DIR/SHA256SUMS.txt"
