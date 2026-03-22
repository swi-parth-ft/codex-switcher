#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Codex Switcher"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
PLIST_ID="com.codex.switcher.menubar"
LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
PLIST_PATH="${LAUNCH_AGENTS_DIR}/${PLIST_ID}.plist"
LOGS_DIR="${HOME}/Library/Logs/CodexSwitcherMenuBar"

mkdir -p "${LAUNCH_AGENTS_DIR}"
mkdir -p "${LOGS_DIR}"

if [[ ! -d "${APP_DIR}" ]]; then
  "${ROOT_DIR}/build-app.sh"
fi

cat > "${PLIST_PATH}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${PLIST_ID}</string>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
  </array>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>${APP_DIR}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${LOGS_DIR}/launchagent.log</string>
  <key>StandardErrorPath</key>
  <string>${LOGS_DIR}/launchagent.error.log</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/${PLIST_ID}" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "${PLIST_PATH}"
launchctl enable "gui/$(id -u)/${PLIST_ID}"
open "${APP_DIR}"

echo "Installed LaunchAgent at ${PLIST_PATH}"
