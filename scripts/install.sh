#!/bin/bash
# Build, install, and start IP Menubar (menu bar IP + country).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="IP Menubar"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
BUNDLE_ID="com.ali.ip-menubar"
PLIST_SRC="${ROOT}/launchd/${BUNDLE_ID}.plist"
PLIST_DEST="${HOME}/Library/LaunchAgents/${BUNDLE_ID}.plist"
CONFIG_DIR="${HOME}/.config/ip-menubar"
CONFIG_FILE="${CONFIG_DIR}/config.json"
EXECUTABLE="${APP_DIR}/Contents/MacOS/IPMenubar"
GUI_DOMAIN="gui/$(id -u)"

log() { printf '%s\n' "$*"; }

unload_agent() {
  launchctl bootout "${GUI_DOMAIN}/${BUNDLE_ID}" >/dev/null 2>&1 || true
  launchctl unload "${PLIST_DEST}" >/dev/null 2>&1 || true
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  log "ERROR: IP Menubar is macOS-only."
  exit 1
fi

log "Building release binary…"
cd "${ROOT}"
swift build -c release --product IPMenubar
BIN_DIR="$(swift build -c release --product IPMenubar --show-bin-path)"
BIN="${BIN_DIR}/IPMenubar"
if [[ ! -x "${BIN}" ]]; then
  log "ERROR: expected binary at ${BIN}"
  exit 1
fi

log "Stopping any running instance…"
unload_agent
if [[ -x "${EXECUTABLE}" ]]; then
  pkill -f "${EXECUTABLE}" >/dev/null 2>&1 || true
fi

log "Installing ${APP_DIR}…"
mkdir -p "${HOME}/Applications"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
cp "${BIN}" "${EXECUTABLE}"
chmod 755 "${EXECUTABLE}"
printf 'APPL????' > "${APP_DIR}/Contents/PkgInfo"

cat > "${APP_DIR}/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>IPMenubar</string>
	<key>CFBundleIdentifier</key>
	<string>com.ali.ip-menubar</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>IP Menubar</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSAppTransportSecurity</key>
	<dict>
		<key>NSAllowsArbitraryLoads</key>
		<true/>
	</dict>
</dict>
</plist>
EOF

xattr -cr "${APP_DIR}" >/dev/null 2>&1 || true
codesign --force --sign - --identifier "${BUNDLE_ID}" "${APP_DIR}" >/dev/null

mkdir -p "${CONFIG_DIR}"
if [[ ! -f "${CONFIG_FILE}" ]]; then
  cp "${ROOT}/config.example.json" "${CONFIG_FILE}"
  log "Wrote default config at ${CONFIG_FILE}"
else
  log "Keeping existing config at ${CONFIG_FILE}"
fi

mkdir -p "${HOME}/Library/LaunchAgents"
mkdir -p "${HOME}/Library/Logs"
sed \
  -e "s|__EXECUTABLE__|${EXECUTABLE}|g" \
  -e "s|__HOME__|${HOME}|g" \
  "${PLIST_SRC}" > "${PLIST_DEST}"

log "Loading LaunchAgent ${BUNDLE_ID}…"
launchctl bootstrap "${GUI_DOMAIN}" "${PLIST_DEST}" >/dev/null 2>&1 || \
  launchctl load -w "${PLIST_DEST}" >/dev/null 2>&1 || true
launchctl enable "${GUI_DOMAIN}/${BUNDLE_ID}" >/dev/null 2>&1 || true
launchctl kickstart -k "${GUI_DOMAIN}/${BUNDLE_ID}" >/dev/null 2>&1 || \
  open "${APP_DIR}" || true

log ""
log "Installed. Public IP and country should appear in the menu bar."
log "Config:  ${CONFIG_FILE}"
log "Hide:    set \"enabled\": false in the config (or uncheck Enabled in the menu)"
log "Remove:  ${ROOT}/scripts/uninstall.sh"
