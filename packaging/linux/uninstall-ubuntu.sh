#!/usr/bin/env bash
set -euo pipefail

PURGE=false
PURGE_USER_DATA=false
ASSUME_YES=false

usage() {
  cat <<'EOF'
Uninstall RemoteDesk from Ubuntu.

Usage:
  packaging/linux/uninstall-ubuntu.sh [options]

Options:
  --purge             Purge package and system state (/var/lib/remotedesk, /var/log/remotedesk)
  --purge-user-data   Also delete current user's ~/.config/remotedesk and ~/.local/share/remotedesk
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

if ! command -v apt-get >/dev/null 2>&1; then
  echo "Error: apt-get is required. This uninstaller targets Ubuntu / Debian systems." >&2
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
    read -r -p "Purge RemoteDesk and remove /var/lib/remotedesk? [y/N] " reply
  else
    read -r -p "Uninstall RemoteDesk package? [y/N] " reply
  fi
  if [[ ! "$reply" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
  if [[ "$(id -u)" -ne 0 ]] && systemctl --user status >/dev/null 2>&1; then
    systemctl --user disable --now remotedesk-session-bridge.service 2>/dev/null || true
  fi
  run_root systemctl disable --now remotedesk-agent.service 2>/dev/null || true
fi

if dpkg-query -W -f='${Status}' remotedesk 2>/dev/null | grep -q "install ok"; then
  if [[ "$PURGE" == true ]]; then
    echo "[uninstall-ubuntu] Purging remotedesk package..."
    run_root apt-get purge -y remotedesk
  else
    echo "[uninstall-ubuntu] Removing remotedesk package..."
    run_root apt-get remove -y remotedesk
  fi
else
  echo "[uninstall-ubuntu] Package 'remotedesk' is not currently installed via dpkg."
  if [[ "$PURGE" == true ]]; then
    run_root rm -rf /var/lib/remotedesk /var/log/remotedesk /run/remotedesk
  fi
fi

if command -v systemctl >/dev/null 2>&1; then
  run_root systemctl daemon-reload || true
  if [[ "$(id -u)" -ne 0 ]] && systemctl --user status >/dev/null 2>&1; then
    systemctl --user daemon-reload || true
  fi
fi

if [[ "$PURGE_USER_DATA" == true ]]; then
  CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/remotedesk"
  DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/remotedesk"
  echo "[uninstall-ubuntu] Removing user data: $CONFIG_DIR and $DATA_DIR"
  rm -rf "$CONFIG_DIR" "$DATA_DIR"
fi

echo "RemoteDesk uninstall complete."
