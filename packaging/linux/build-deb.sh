#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

VERSION=""
DISTRO_TAG=""
SKIP_NATIVE=false
SKIP_DOTNET=false
STREAMCORE_SO=""
GUI_PUBLISH_DIR=""
AGENT_PUBLISH_DIR=""

usage() {
  cat <<'EOF'
Build RemoteDesk Debian (.deb) package for Ubuntu amd64.

Usage:
  packaging/linux/build-deb.sh [options]

Options:
  --version <ver>            Override package version (default: src/RemoteDesk/RemoteDesk.csproj)
  --distro-tag <tag>         Optional distro tag in output .deb name (e.g. ubuntu24.04)
  --skip-native              Skip building native libRemoteDesk.StreamCore.so
  --skip-dotnet              Skip running dotnet publish (requires --gui-publish-dir and --agent-publish-dir)
  --streamcore-so <path>     Path to prebuilt libRemoteDesk.StreamCore.so
  --gui-publish-dir <path>   Path to pre-published RemoteDesk.Linux linux-x64 directory
  --agent-publish-dir <path> Path to pre-published RemoteDesk.Agent.Linux linux-x64 directory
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
    --distro-tag)
      [[ $# -ge 2 ]] || { echo "Error: --distro-tag requires a value" >&2; exit 1; }
      DISTRO_TAG="$2"
      shift 2
      ;;
    --skip-native)
      SKIP_NATIVE=true
      shift
      ;;
    --skip-dotnet)
      SKIP_DOTNET=true
      shift
      ;;
    --streamcore-so)
      [[ $# -ge 2 ]] || { echo "Error: --streamcore-so requires a value" >&2; exit 1; }
      STREAMCORE_SO="$2"
      shift 2
      ;;
    --gui-publish-dir)
      [[ $# -ge 2 ]] || { echo "Error: --gui-publish-dir requires a value" >&2; exit 1; }
      GUI_PUBLISH_DIR="$2"
      shift 2
      ;;
    --agent-publish-dir)
      [[ $# -ge 2 ]] || { echo "Error: --agent-publish-dir requires a value" >&2; exit 1; }
      AGENT_PUBLISH_DIR="$2"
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

for cmd in dpkg-deb sha256sum install; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command '$cmd' not found." >&2
    exit 1
  fi
done

if [[ -z "$VERSION" ]]; then
  CSPROJ_PATH="$REPO_ROOT/src/RemoteDesk/RemoteDesk.csproj"
  if [[ ! -f "$CSPROJ_PATH" ]]; then
    echo "Error: cannot find $CSPROJ_PATH to read version." >&2
    exit 1
  fi
  VERSION="$(sed -n 's/.*<Version>\([^<]*\)<\/Version>.*/\1/p' "$CSPROJ_PATH" | head -n 1 | tr -d '[:space:]\r')"
fi

VERSION="${VERSION#v}"
if [[ -z "$VERSION" || ! "$VERSION" =~ ^[0-9] ]]; then
  echo "Error: invalid Debian package version '$VERSION'." >&2
  exit 1
fi

if [[ -n "$DISTRO_TAG" && ! "$DISTRO_TAG" =~ ^[a-zA-Z0-9._-]+$ ]]; then
  echo "Error: invalid --distro-tag '$DISTRO_TAG'." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# 1. Resolve or build libRemoteDesk.StreamCore.so
if [[ -n "$STREAMCORE_SO" ]]; then
  if [[ ! -f "$STREAMCORE_SO" ]]; then
    echo "Error: --streamcore-so file not found: $STREAMCORE_SO" >&2
    exit 1
  fi
else
  if [[ "$SKIP_NATIVE" == false ]]; then
    if [[ ! -f "$REPO_ROOT/native/build_streamcore_linux.sh" ]]; then
      echo "Error: native/build_streamcore_linux.sh not found." >&2
      exit 1
    fi
    echo "[build-deb] Building native StreamCore shared library..."
    bash "$REPO_ROOT/native/build_streamcore_linux.sh"
  fi

  for candidate in \
    "$REPO_ROOT/src/RemoteDesk.Linux/Native/libRemoteDesk.StreamCore.so" \
    "$REPO_ROOT/src/RemoteDesk.StreamCore/build-linux/libRemoteDesk.StreamCore.so"; do
    if [[ -f "$candidate" ]]; then
      STREAMCORE_SO="$candidate"
      break
    fi
  done

  if [[ -z "$STREAMCORE_SO" ]]; then
    echo "Error: libRemoteDesk.StreamCore.so not found. Pass --streamcore-so <path> or omit --skip-native." >&2
    exit 1
  fi
fi

# 2. Resolve or publish RemoteDesk.Linux & RemoteDesk.Agent.Linux
if [[ -z "$GUI_PUBLISH_DIR" ]]; then
  if [[ "$SKIP_DOTNET" == true ]]; then
    echo "Error: --gui-publish-dir is required when --skip-dotnet is set." >&2
    exit 1
  fi
  GUI_CSPROJ="$REPO_ROOT/src/RemoteDesk.Linux/RemoteDesk.Linux.csproj"
  if [[ ! -f "$GUI_CSPROJ" ]]; then
    echo "Error: $GUI_CSPROJ not found." >&2
    exit 1
  fi
  GUI_PUBLISH_DIR="$WORK_DIR/publish-gui"
  echo "[build-deb] Publishing RemoteDesk.Linux (linux-x64, self-contained)..."
  dotnet publish "$GUI_CSPROJ" \
    -c Release \
    -r linux-x64 \
    --self-contained true \
    -p:DebugType=None \
    -p:Version="$VERSION" \
    -o "$GUI_PUBLISH_DIR"
elif [[ ! -d "$GUI_PUBLISH_DIR" ]]; then
  echo "Error: --gui-publish-dir directory not found: $GUI_PUBLISH_DIR" >&2
  exit 1
fi

if [[ -z "$AGENT_PUBLISH_DIR" ]]; then
  if [[ "$SKIP_DOTNET" == true ]]; then
    echo "Error: --agent-publish-dir is required when --skip-dotnet is set." >&2
    exit 1
  fi
  AGENT_CSPROJ="$REPO_ROOT/src/RemoteDesk.Agent.Linux/RemoteDesk.Agent.Linux.csproj"
  if [[ ! -f "$AGENT_CSPROJ" ]]; then
    echo "Error: $AGENT_CSPROJ not found." >&2
    exit 1
  fi
  AGENT_PUBLISH_DIR="$WORK_DIR/publish-agent"
  echo "[build-deb] Publishing RemoteDesk.Agent.Linux (linux-x64, self-contained)..."
  dotnet publish "$AGENT_CSPROJ" \
    -c Release \
    -r linux-x64 \
    --self-contained true \
    -p:DebugType=None \
    -p:Version="$VERSION" \
    -o "$AGENT_PUBLISH_DIR"
elif [[ ! -d "$AGENT_PUBLISH_DIR" ]]; then
  echo "Error: --agent-publish-dir directory not found: $AGENT_PUBLISH_DIR" >&2
  exit 1
fi

# 3. Stage package root
STAGE_DIR="$WORK_DIR/stage"
OPT_DIR="$STAGE_DIR/opt/remotedesk"

mkdir -p \
  "$STAGE_DIR/DEBIAN" \
  "$OPT_DIR" \
  "$STAGE_DIR/usr/bin" \
  "$STAGE_DIR/usr/share/applications" \
  "$STAGE_DIR/usr/share/icons/hicolor/256x256/apps" \
  "$STAGE_DIR/lib/systemd/system" \
  "$STAGE_DIR/usr/lib/systemd/user" \
  "$STAGE_DIR/usr/share/polkit-1/actions"

# Check for conflicting app metadata files before merging GUI and Agent publish directories
for meta_file in "$GUI_PUBLISH_DIR"/*.deps.json "$GUI_PUBLISH_DIR"/*.runtimeconfig.json; do
  [[ -e "$meta_file" ]] || continue
  base_name="$(basename "$meta_file")"
  if [[ -e "$AGENT_PUBLISH_DIR/$base_name" ]]; then
    echo "Error: conflicting metadata filename '$base_name' in both GUI and Agent publish directories." >&2
    exit 1
  fi
done

cp -a "$GUI_PUBLISH_DIR/." "$OPT_DIR/"
cp -a "$AGENT_PUBLISH_DIR/." "$OPT_DIR/"

# Verify both binaries and their own .deps.json / .runtimeconfig.json are preserved
verify_dotnet_metadata() {
  local src_dir="$1"
  local label="$2"
  local meta
  for meta in "$src_dir"/*.deps.json "$src_dir"/*.runtimeconfig.json; do
    [[ -e "$meta" ]] || continue
    local base_name
    base_name="$(basename "$meta")"
    if [[ ! -f "$OPT_DIR/$base_name" ]]; then
      echo "Error: missing staged $label metadata file '$base_name' in /opt/remotedesk." >&2
      exit 1
    fi
  done
}

verify_dotnet_metadata "$GUI_PUBLISH_DIR" "GUI"
verify_dotnet_metadata "$AGENT_PUBLISH_DIR" "Agent"

ensure_entry_binary() {
  local expected_name="$1"
  local alt_name="$2"
  if [[ -f "$OPT_DIR/$expected_name" ]]; then
    chmod 0755 "$OPT_DIR/$expected_name"
  elif [[ -f "$OPT_DIR/$alt_name" ]]; then
    chmod 0755 "$OPT_DIR/$alt_name"
    cat > "$OPT_DIR/$expected_name" <<EOF
#!/usr/bin/env bash
exec "/opt/remotedesk/$alt_name" "\$@"
EOF
    chmod 0755 "$OPT_DIR/$expected_name"
  else
    echo "Error: neither '$expected_name' nor '$alt_name' was found in staged /opt/remotedesk." >&2
    exit 1
  fi
}

ensure_entry_binary "remotedesk" "RemoteDesk.Linux"
ensure_entry_binary "remotedesk-agent" "RemoteDesk.Agent.Linux"

install -m 0755 "$STREAMCORE_SO" "$OPT_DIR/libRemoteDesk.StreamCore.so"

if [[ -f "$REPO_ROOT/LICENSE" ]]; then
  install -m 0644 "$REPO_ROOT/LICENSE" "$OPT_DIR/LICENSE"
else
  echo "Error: LICENSE file not found at $REPO_ROOT/LICENSE." >&2
  exit 1
fi

ln -s "/opt/remotedesk/remotedesk" "$STAGE_DIR/usr/bin/remotedesk"
ln -s "/opt/remotedesk/remotedesk-agent" "$STAGE_DIR/usr/bin/remotedesk-agent"

install -m 0644 "$SCRIPT_DIR/remotedesk.desktop" "$STAGE_DIR/usr/share/applications/remotedesk.desktop"
install -m 0644 "$REPO_ROOT/src/RemoteDesk/Assets/remotedesk.png" "$STAGE_DIR/usr/share/icons/hicolor/256x256/apps/remotedesk.png"
install -m 0644 "$SCRIPT_DIR/remotedesk-agent.service" "$STAGE_DIR/lib/systemd/system/remotedesk-agent.service"
install -m 0644 "$SCRIPT_DIR/remotedesk-session-bridge.service" "$STAGE_DIR/usr/lib/systemd/user/remotedesk-session-bridge.service"
install -m 0644 "$SCRIPT_DIR/io.remotedesk.agent.policy" "$STAGE_DIR/usr/share/polkit-1/actions/io.remotedesk.agent.policy"

# 4. Write DEBIAN metadata and maintainer scripts
INSTALLED_SIZE_KB="$(du -sk --exclude="$STAGE_DIR/DEBIAN" "$STAGE_DIR" | awk '{print $1}')"

cat > "$STAGE_DIR/DEBIAN/control" <<EOF
Package: remotedesk
Version: $VERSION
Section: net
Priority: optional
Architecture: amd64
Installed-Size: $INSTALLED_SIZE_KB
Maintainer: zhengbaiyang
Depends: libc6 (>= 2.35), libssl3 | libssl3t64, libavcodec58 | libavcodec60 | libavcodec61 | libavcodec62 | libavcodec-extra, libavutil56 | libavutil58 | libavutil59 | libavutil60, libswscale5 | libswscale7 | libswscale8 | libswscale9, libpulse0, libx11-6, libfontconfig1, libice6, libsm6
Recommends: xclip, wl-clipboard, x11-xserver-utils, mesa-va-drivers
Homepage: https://github.com/zhengbaiyang/remote-desk
Description: RemoteDesk high-refresh-rate cross-platform remote desktop platform
 RemoteDesk provides low-latency native StreamCore video/audio streaming,
 EasyTier P2P virtual networking, Sunshine host integration, and a systemd
 background agent daemon for Ubuntu desktop and headless hosts.
EOF

cat > "$STAGE_DIR/DEBIAN/postinst" <<'EOF'
#!/usr/bin/env bash
set -e

for bin in /opt/remotedesk/remotedesk /opt/remotedesk/remotedesk-agent /opt/remotedesk/RemoteDesk.Linux /opt/remotedesk/RemoteDesk.Agent.Linux; do
  if [ -f "$bin" ]; then
    chmod 0755 "$bin" || true
  fi
done

if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload || true
fi

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi

if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi

exit 0
EOF

cat > "$STAGE_DIR/DEBIAN/prerm" <<'EOF'
#!/usr/bin/env bash
set -e

case "${1:-}" in
  remove|upgrade|deconfigure)
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      if systemctl is-active --quiet remotedesk-agent.service 2>/dev/null; then
        systemctl stop remotedesk-agent.service || true
      fi
      if [ "${1:-}" = "remove" ] && systemctl is-enabled --quiet remotedesk-agent.service 2>/dev/null; then
        systemctl disable remotedesk-agent.service || true
      fi
    fi
    ;;
esac

exit 0
EOF

cat > "$STAGE_DIR/DEBIAN/postrm" <<'EOF'
#!/usr/bin/env bash
set -e

if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload || true
fi

if [ "${1:-}" = "purge" ]; then
  rm -rf /var/lib/remotedesk /var/log/remotedesk /run/remotedesk
fi

exit 0
EOF

chmod 0644 "$STAGE_DIR/DEBIAN/control"
chmod 0755 "$STAGE_DIR/DEBIAN/postinst" "$STAGE_DIR/DEBIAN/prerm" "$STAGE_DIR/DEBIAN/postrm"

# 5. Build .deb and sha256 checksum
OUT_DIR="$REPO_ROOT/artifacts/releases/$VERSION"
mkdir -p "$OUT_DIR"

if [[ -n "$DISTRO_TAG" ]]; then
  DEB_FILENAME="remotedesk_${VERSION}_${DISTRO_TAG}_amd64.deb"
else
  DEB_FILENAME="remotedesk_${VERSION}_amd64.deb"
fi
DEB_PATH="$OUT_DIR/$DEB_FILENAME"

echo "[build-deb] Building $DEB_PATH..."
dpkg-deb --build --root-owner-group "$STAGE_DIR" "$DEB_PATH"

(
  cd "$OUT_DIR"
  sha256sum "$DEB_FILENAME" > "$DEB_FILENAME.sha256"
)

echo "[build-deb] Done:"
echo "  DEB:    $DEB_PATH"
echo "  SHA256: $DEB_PATH.sha256"
