#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

APP_PATH=""
DMG_PATH=""
FROM_SOURCE=false
ENABLE_SERVICE=""
DAEMON_ONLY=false
ASSUME_YES=false
MOUNT_POINT=""

usage() {
  cat <<'EOF'
Install RemoteDesk on macOS 13.0+ (Apple Silicon arm64 & Intel x86_64 Universal2).

Usage:
  packaging/macos/install-macos.sh [options]

Options:
  --app <path>        Path to a built RemoteDesk.app bundle
  --dmg <path>        Path to a RemoteDesk-*-macos-universal.dmg disk image
  --from-source       Build Universal2 RemoteDesk.app from source before installing
  --enable-service    Install and start LaunchDaemon (com.remotedesk.agent) and LaunchAgent
  --no-service        Do not install launchd services
  --daemon-only       Only install the root LaunchDaemon (skip per-user LaunchAgent)
  -y, --yes           Non-interactive mode (accept defaults)
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ $# -ge 2 ]] || { echo "Error: --app requires a directory path" >&2; exit 1; }
      APP_PATH="$2"
      shift 2
      ;;
    --dmg)
      [[ $# -ge 2 ]] || { echo "Error: --dmg requires a file path" >&2; exit 1; }
      DMG_PATH="$2"
      shift 2
      ;;
    --from-source)
      FROM_SOURCE=true
      shift
      ;;
    --enable-service)
      ENABLE_SERVICE="yes"
      shift
      ;;
    --no-service)
      ENABLE_SERVICE="no"
      shift
      ;;
    --daemon-only)
      DAEMON_ONLY=true
      shift
      ;;
    -y|--yes)
      ASSUME_YES=true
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
  echo "Error: install-macos.sh must be run on macOS." >&2
  exit 1
fi

MACOS_VER="$(sw_vers -productVersion)"
MACOS_MAJOR="${MACOS_VER%%.*}"
if [[ "$MACOS_MAJOR" -lt 13 ]]; then
  echo "Error: RemoteDesk requires macOS 13.0 (Ventura) or later (detected: $MACOS_VER)." >&2
  exit 1
fi

ARCH="$(uname -m)"
echo "[install-macos] Detected macOS $MACOS_VER ($ARCH)"

cleanup() {
  local rc=$?
  if [[ -n "$MOUNT_POINT" && -d "$MOUNT_POINT" ]]; then
    hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 || true
    rmdir "$MOUNT_POINT" >/dev/null 2>&1 || true
  fi
  exit "$rc"
}
trap cleanup EXIT

run_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

if [[ "$FROM_SOURCE" == true ]]; then
  echo "[install-macos] Building Universal2 bundle from source..."
  bash "$SCRIPT_DIR/build_macos_universal.sh" --skip-dmg
  APP_PATH="$REPO_ROOT/dist/macos/RemoteDesk.app"
fi

if [[ -n "$DMG_PATH" ]]; then
  if [[ ! -f "$DMG_PATH" ]]; then
    echo "Error: DMG file not found: $DMG_PATH" >&2
    exit 1
  fi
  MOUNT_POINT="$(mktemp -d /tmp/remotedesk-dmg.XXXXXX)"
  echo "[install-macos] Mounting $DMG_PATH..."
  hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_POINT" -quiet
  APP_PATH="$MOUNT_POINT/RemoteDesk.app"
fi

if [[ -z "$APP_PATH" ]]; then
  if [[ -d "$REPO_ROOT/dist/macos/RemoteDesk.app" ]]; then
    APP_PATH="$REPO_ROOT/dist/macos/RemoteDesk.app"
  else
    FOUND_DMG="$(find "$REPO_ROOT/dist/macos" . -maxdepth 1 -type f -name 'RemoteDesk-*-macos-universal.dmg' 2>/dev/null | sort | tail -n 1 || true)"
    if [[ -n "$FOUND_DMG" ]]; then
      MOUNT_POINT="$(mktemp -d /tmp/remotedesk-dmg.XXXXXX)"
      echo "[install-macos] Mounting $FOUND_DMG..."
      hdiutil attach "$FOUND_DMG" -nobrowse -readonly -mountpoint "$MOUNT_POINT" -quiet
      APP_PATH="$MOUNT_POINT/RemoteDesk.app"
    fi
  fi
fi

if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  echo "Error: RemoteDesk.app not found. Pass --app <path>, --dmg <path>, or --from-source." >&2
  exit 1
fi

DEST_APP="/Applications/RemoteDesk.app"
echo "[install-macos] Installing $APP_PATH -> $DEST_APP..."

# Gracefully close existing app instance if running
if pgrep -x RemoteDeskApp >/dev/null 2>&1; then
  osascript -e 'tell application "RemoteDesk" to quit' >/dev/null 2>&1 || true
  sleep 1
fi

run_root rm -rf "$DEST_APP"
run_root ditto "$APP_PATH" "$DEST_APP"
run_root xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true

# Symlink remotedesk-agent CLI into /usr/local/bin
echo "[install-macos] Linking /usr/local/bin/remotedesk-agent..."
run_root mkdir -p /usr/local/bin
run_root ln -sfn "$DEST_APP/Contents/MacOS/remotedesk-agent" /usr/local/bin/remotedesk-agent

if [[ -z "$ENABLE_SERVICE" ]]; then
  if [[ "$ASSUME_YES" == true ]]; then
    ENABLE_SERVICE="yes"
  elif [[ -t 0 ]]; then
    read -r -p "Install and start launchd background daemon (EasyTier TUN + host agent)? [Y/n] " reply
    if [[ -z "$reply" || "$reply" =~ ^[Yy]$ ]]; then
      ENABLE_SERVICE="yes"
    else
      ENABLE_SERVICE="no"
    fi
  else
    ENABLE_SERVICE="no"
  fi
fi

if [[ "$ENABLE_SERVICE" == "yes" ]]; then
  DAEMON_PLIST_SRC="$SCRIPT_DIR/com.remotedesk.agent.plist"
  if [[ ! -f "$DAEMON_PLIST_SRC" ]]; then
    DAEMON_PLIST_SRC="$DEST_APP/Contents/Resources/LaunchAgents/com.remotedesk.agent.plist"
  fi
  USERAGENT_PLIST_SRC="$SCRIPT_DIR/com.remotedesk.useragent.plist"
  if [[ ! -f "$USERAGENT_PLIST_SRC" ]]; then
    USERAGENT_PLIST_SRC="$DEST_APP/Contents/Resources/LaunchAgents/com.remotedesk.useragent.plist"
  fi

  DAEMON_PLIST_DEST="/Library/LaunchDaemons/com.remotedesk.agent.plist"
  echo "[install-macos] Installing LaunchDaemon ($DAEMON_PLIST_DEST)..."
  run_root mkdir -p "/Library/Application Support/RemoteDesk" "/Library/Logs/RemoteDesk"
  run_root chmod 0750 "/Library/Application Support/RemoteDesk"
  run_root chmod 0755 "/Library/Logs/RemoteDesk"
  run_root install -o root -g wheel -m 0644 "$DAEMON_PLIST_SRC" "$DAEMON_PLIST_DEST"

  run_root launchctl bootout system/com.remotedesk.agent 2>/dev/null || true
  run_root launchctl bootstrap system "$DAEMON_PLIST_DEST"
  run_root launchctl kickstart -k system/com.remotedesk.agent 2>/dev/null || true

  if [[ "$DAEMON_ONLY" == false ]]; then
    TARGET_USER="${SUDO_USER:-$USER}"
    if [[ -n "$TARGET_USER" && "$TARGET_USER" != "root" ]]; then
      TARGET_UID="$(id -u "$TARGET_USER")"
      TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || eval echo "~$TARGET_USER")"
      USER_AGENTS_DIR="$TARGET_HOME/Library/LaunchAgents"
      USER_LOGS_DIR="$TARGET_HOME/Library/Logs/RemoteDesk"
      USER_PLIST_DEST="$USER_AGENTS_DIR/com.remotedesk.useragent.plist"

      echo "[install-macos] Installing LaunchAgent ($USER_PLIST_DEST) for user '$TARGET_USER'..."
      mkdir -p "$USER_AGENTS_DIR" "$USER_LOGS_DIR"
      sed \
        -e "s|/tmp/com.remotedesk.useragent.stdout.log|${USER_LOGS_DIR}/useragent.stdout.log|g" \
        -e "s|/tmp/com.remotedesk.useragent.stderr.log|${USER_LOGS_DIR}/useragent.stderr.log|g" \
        "$USERAGENT_PLIST_SRC" > "$USER_PLIST_DEST"
      chmod 0644 "$USER_PLIST_DEST"
      if [[ "$(id -u)" -eq 0 ]]; then
        chown -R "$TARGET_USER":staff "$USER_LOGS_DIR" "$USER_PLIST_DEST"
      fi

      if [[ "$(id -u)" -eq 0 ]]; then
        launchctl bootout "gui/$TARGET_UID/com.remotedesk.useragent" 2>/dev/null || true
        launchctl bootstrap "gui/$TARGET_UID" "$USER_PLIST_DEST" 2>/dev/null || true
      else
        launchctl bootout "gui/$TARGET_UID/com.remotedesk.useragent" 2>/dev/null || true
        launchctl bootstrap "gui/$TARGET_UID" "$USER_PLIST_DEST" 2>/dev/null || true
      fi
    fi
  fi
fi

echo
echo "RemoteDesk macOS installation complete."
echo "  - Launch GUI:       open /Applications/RemoteDesk.app"
echo "  - Agent CLI:        remotedesk-agent --help"
echo "  - Daemon status:    sudo launchctl print system/com.remotedesk.agent"
echo "  - Daemon logs:      tail -f /Library/Logs/RemoteDesk/agent.stdout.log"
echo
echo "Important macOS Privacy Permissions (System Settings -> Privacy & Security):"
echo "  1. Screen Recording: grant access to RemoteDesk (and Sunshine for host mode)"
echo "  2. Accessibility:    grant access to RemoteDesk for remote input & game mouse lock"
echo "  3. Local Network:    allow RemoteDesk for LAN discovery and EasyTier P2P"
