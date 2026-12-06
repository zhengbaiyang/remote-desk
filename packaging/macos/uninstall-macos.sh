#!/usr/bin/env bash
set -euo pipefail

PURGE=false
PURGE_USER_DATA=false
ASSUME_YES=false

usage() {
  cat <<'EOF'
Uninstall RemoteDesk from macOS.

Usage:
  packaging/macos/uninstall-macos.sh [options]

Options:
  --purge             Remove system daemon state (/Library/Application Support/RemoteDesk, /Library/Logs/RemoteDesk)
  --purge-user-data   Also delete current user's ~/Library/Application Support/RemoteDesk, logs, caches, and preferences
  -y, --yes           Non-interactive mode (skip confirmation prompt)
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge)
      PURGE=true
      shift
      ;;
    --purge-user-data)
      PURGE_USER_DATA=true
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
  echo "Error: uninstall-macos.sh must be run on macOS." >&2
  exit 1
fi

run_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

if [[ "$ASSUME_YES" == false && -t 0 ]]; then
  if [[ "$PURGE" == true ]]; then
    read -r -p "Uninstall RemoteDesk and purge /Library/Application Support/RemoteDesk? [y/N] " reply
  else
    read -r -p "Uninstall RemoteDesk from /Applications and remove launchd services? [y/N] " reply
  fi
  if [[ ! "$reply" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

# 1. Quit GUI app if running
if pgrep -x RemoteDeskApp >/dev/null 2>&1; then
  echo "[uninstall-macos] Stopping RemoteDesk.app..."
  osascript -e 'tell application "RemoteDesk" to quit' >/dev/null 2>&1 || true
  sleep 1
  pkill -x RemoteDeskApp 2>/dev/null || true
fi

# 2. Unload and remove user LaunchAgent
TARGET_USER="${SUDO_USER:-$USER}"
if [[ -n "$TARGET_USER" && "$TARGET_USER" != "root" ]]; then
  TARGET_UID="$(id -u "$TARGET_USER")"
  TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || eval echo "~$TARGET_USER")"
  USER_PLIST="$TARGET_HOME/Library/LaunchAgents/com.remotedesk.useragent.plist"
  if [[ -f "$USER_PLIST" ]]; then
    echo "[uninstall-macos] Removing LaunchAgent ($USER_PLIST)..."
    launchctl bootout "gui/$TARGET_UID/com.remotedesk.useragent" 2>/dev/null || true
    rm -f "$USER_PLIST"
  fi
fi

# 3. Unload and remove system LaunchDaemon
DAEMON_PLIST="/Library/LaunchDaemons/com.remotedesk.agent.plist"
if [[ -f "$DAEMON_PLIST" ]]; then
  echo "[uninstall-macos] Removing LaunchDaemon ($DAEMON_PLIST)..."
  run_root launchctl bootout system/com.remotedesk.agent 2>/dev/null || true
  run_root rm -f "$DAEMON_PLIST"
fi

# 4. Remove /usr/local/bin/remotedesk-agent symlink
CLI_LINK="/usr/local/bin/remotedesk-agent"
if [[ -L "$CLI_LINK" ]]; then
  echo "[uninstall-macos] Removing $CLI_LINK..."
  run_root rm -f "$CLI_LINK"
fi

# 5. Remove /Applications/RemoteDesk.app
DEST_APP="/Applications/RemoteDesk.app"
if [[ -d "$DEST_APP" ]]; then
  echo "[uninstall-macos] Removing $DEST_APP..."
  run_root rm -rf "$DEST_APP"
fi

# 6. Purge system daemon state if requested
if [[ "$PURGE" == true ]]; then
  echo "[uninstall-macos] Purging system data..."
  run_root rm -rf \
    "/Library/Application Support/RemoteDesk" \
    "/Library/Logs/RemoteDesk" \
    "/var/run/remotedesk"
fi

# 7. Purge user configuration/data if requested
if [[ "$PURGE_USER_DATA" == true ]]; then
  USER_HOME="${TARGET_HOME:-$HOME}"
  echo "[uninstall-macos] Purging user data under $USER_HOME/Library..."
  rm -rf \
    "$USER_HOME/Library/Application Support/RemoteDesk" \
    "$USER_HOME/Library/Logs/RemoteDesk" \
    "$USER_HOME/Library/Caches/com.remotedesk.macos" \
    "$USER_HOME/Library/Preferences/com.remotedesk.macos.plist"
fi

echo "RemoteDesk macOS uninstall complete."
