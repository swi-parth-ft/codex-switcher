#!/usr/bin/env bash

set -euo pipefail

PLIST_ID="com.codex.switcher.menubar"
PLIST_PATH="${HOME}/Library/LaunchAgents/${PLIST_ID}.plist"
SERVICE_TARGET="gui/$(id -u)/${PLIST_ID}"

if launchctl print "${SERVICE_TARGET}" >/dev/null 2>&1; then
  launchctl bootout "${SERVICE_TARGET}"
fi

rm -f -- "${PLIST_PATH}"

if launchctl print "${SERVICE_TARGET}" >/dev/null 2>&1; then
  echo "LaunchAgent is still loaded: ${SERVICE_TARGET}" >&2
  exit 1
fi

echo "Removed ${PLIST_PATH}"
