#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

DEB_PATH=""
FROM_SOURCE=false
ENABLE_SERVICE=""
ASSUME_YES=false

usage() {
  cat <<'EOF'
Install RemoteDesk on Ubuntu 22.04 / 24.04 LTS (x86_64).

Usage:
  packaging/linux/install-ubuntu.sh [options]

Options:
  --deb <path>        Path to a local remotedesk_*_amd64.deb package
  --from-source       Build the .deb package from source before installing
  --enable-service    Enable and start remotedesk-agent.service (and session bridge if available)
  --no-service        Do not enable systemd services after installation
  -y, --yes           Non-interactive mode (accept defaults)
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --deb)
      [[ $# -ge 2 ]] || { echo "Error: --deb requires a file path" >&2; exit 1; }
      DEB_PATH="$2"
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

ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
if [[ "$ARCH" != "amd64" && "$ARCH" != "x86_64" ]]; then
  echo "Error: RemoteDesk Ubuntu package currently supports amd64/x86_64 only (detected: $ARCH)." >&2
  exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
  echo "Error: apt-get is required. This installer targets Ubuntu / Debian systems." >&2
  exit 1
fi

run_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

if [[ "$FROM_SOURCE" == true ]]; then
  echo "[install-ubuntu] Building .deb package from source..."
  bash "$SCRIPT_DIR/build-deb.sh"
fi

if [[ -z "$DEB_PATH" ]]; then
  DEB_PATH="$(find "$REPO_ROOT/artifacts/releases" -maxdepth 2 -type f -name 'remotedesk_*_amd64.deb' 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -z "$DEB_PATH" ]]; then
    DEB_PATH="$(find . -maxdepth 1 -type f -name 'remotedesk_*_amd64.deb' 2>/dev/null | sort -V | tail -n 1 || true)"
  fi
fi

if [[ -z "$DEB_PATH" || ! -f "$DEB_PATH" ]]; then
  echo "Error: no remotedesk_*_amd64.deb found. Pass --deb <path> or --from-source." >&2
  exit 1
fi

DEB_ABS_PATH="$(readlink -f "$DEB_PATH")"
echo "[install-ubuntu] Installing $DEB_ABS_PATH via apt-get..."
run_root apt-get update
run_root apt-get install -y "$DEB_ABS_PATH"

echo "[install-ubuntu] Checking X11 / Wayland desktop utilities..."
SESSION_TYPE="${XDG_SESSION_TYPE:-unknown}"
echo "  - Detected session type: $SESSION_TYPE"

MISSING_UTILS=()
command -v xclip >/dev/null 2>&1 || MISSING_UTILS+=("xclip")
command -v wl-copy >/dev/null 2>&1 || MISSING_UTILS+=("wl-clipboard")
command -v xrandr >/dev/null 2>&1 || MISSING_UTILS+=("x11-xserver-utils")

if [[ ${#MISSING_UTILS[@]} -gt 0 ]]; then
  echo "  - Optional recommended packages missing: ${MISSING_UTILS[*]}"
  INSTALL_UTILS=false
  if [[ "$ASSUME_YES" == true ]]; then
    INSTALL_UTILS=true
  elif [[ -t 0 ]]; then
    read -r -p "Install recommended clipboard/display utilities (${MISSING_UTILS[*]})? [Y/n] " reply
    if [[ -z "$reply" || "$reply" =~ ^[Yy]$ ]]; then
      INSTALL_UTILS=true
    fi
  fi
  if [[ "$INSTALL_UTILS" == true ]]; then
    run_root apt-get install -y "${MISSING_UTILS[@]}"
  fi
else
  echo "  - Clipboard and X11 utilities present (xclip, wl-clipboard, xrandr)."
fi

if [[ -z "$ENABLE_SERVICE" ]]; then
  if [[ "$ASSUME_YES" == true ]]; then
    ENABLE_SERVICE="yes"
  elif [[ -t 0 ]]; then
    read -r -p "Enable and start remotedesk-agent.service (system daemon for EasyTier/Sunshine)? [Y/n] " reply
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
  if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
    echo "[install-ubuntu] Enabling remotedesk-agent.service..."
    run_root systemctl daemon-reload
    run_root systemctl enable --now remotedesk-agent.service
    if [[ "$(id -u)" -ne 0 ]] && systemctl --user status >/dev/null 2>&1; then
      echo "[install-ubuntu] Enabling remotedesk-session-bridge.service for current user..."
      systemctl --user daemon-reload || true
      systemctl --user enable --now remotedesk-session-bridge.service || true
    fi
  else
    echo "[install-ubuntu] systemd is not active in this environment; skipping service startup."
  fi
fi

echo
echo "RemoteDesk installation complete."
echo "  - Launch GUI:          remotedesk"
echo "  - Agent CLI:           remotedesk-agent --help"
echo "  - Daemon status:       sudo systemctl status remotedesk-agent.service"
echo "  - User bridge status:  systemctl --user status remotedesk-session-bridge.service"
