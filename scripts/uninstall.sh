#!/bin/bash
# Stop and remove IP Menubar. Pass --purge to also delete config and logs.
set -euo pipefail

APP_NAME="IP Menubar"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
BUNDLE_ID="com.ali.ip-menubar"
PLIST_DEST="${HOME}/Library/LaunchAgents/${BUNDLE_ID}.plist"
CONFIG_DIR="${HOME}/.config/ip-menubar"
EXECUTABLE="${APP_DIR}/Contents/MacOS/IPMenubar"
GUI_DOMAIN="gui/$(id -u)"
PURGE=0

log() { printf '%s\n' "$*"; }

usage() {
  cat <<'EOF'
Usage: ./scripts/uninstall.sh [--purge]

  --purge   Also delete ~/.config/ip-menubar and log files
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge) PURGE=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) log "Unknown option: $1"; usage; exit 1 ;;
  esac
done

log "Stopping LaunchAgent…"
launchctl bootout "${GUI_DOMAIN}/${BUNDLE_ID}" >/dev/null 2>&1 || true
if [[ -f "${PLIST_DEST}" ]]; then
  launchctl unload "${PLIST_DEST}" >/dev/null 2>&1 || true
  rm -f "${PLIST_DEST}"
fi

if [[ -x "${EXECUTABLE}" ]]; then
  pkill -f "${EXECUTABLE}" >/dev/null 2>&1 || true
fi
pkill -f "${APP_DIR}/Contents/MacOS/IPMenubar" >/dev/null 2>&1 || true

if [[ -d "${APP_DIR}" ]]; then
  log "Removing ${APP_DIR}"
  rm -rf "${APP_DIR}"
fi

if [[ "${PURGE}" -eq 1 ]]; then
  log "Removing config and logs…"
  rm -rf "${CONFIG_DIR}"
  rm -f "${HOME}/Library/Logs/ip-menubar.out.log" "${HOME}/Library/Logs/ip-menubar.err.log"
else
  log "Keeping config at ${CONFIG_DIR} (pass --purge to delete)"
fi

log "Uninstalled."
