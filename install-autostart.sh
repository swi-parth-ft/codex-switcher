#!/usr/bin/env bash

set -euo pipefail

umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Codex Switcher"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
PLIST_ID="com.codex.switcher.menubar"
LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
PLIST_PATH="${LAUNCH_AGENTS_DIR}/${PLIST_ID}.plist"
LOGS_DIR="${HOME}/Library/Logs/CodexSwitcherMenuBar"

mkdir -p "${LAUNCH_AGENTS_DIR}"
mkdir -p "${LOGS_DIR}"

# Always rebuild so the LaunchAgent never silently targets an older installed
# bundle left by a previous checkout.
"${ROOT_DIR}/build-app.sh"

APP_EXECUTABLE="${APP_DIR}/Contents/MacOS/CodexSwitcherMenuBar"
if [[ ! -x "${APP_EXECUTABLE}" ]]; then
  echo "Invalid app bundle: missing executable ${APP_EXECUTABLE}" >&2
  exit 1
fi

PLIST_TEMP="$(mktemp "${LAUNCH_AGENTS_DIR}/.${PLIST_ID}.XXXXXX")"
cleanup() {
  if [[ -n "${PLIST_TEMP:-}" && -f "${PLIST_TEMP}" ]]; then
    rm -f -- "${PLIST_TEMP}"
  fi
}
trap cleanup EXIT

/usr/bin/plutil -create xml1 "${PLIST_TEMP}"
/usr/bin/plutil -insert Label -string "${PLIST_ID}" "${PLIST_TEMP}"
/usr/bin/plutil -insert LimitLoadToSessionType -array "${PLIST_TEMP}"
/usr/bin/plutil -insert LimitLoadToSessionType.0 -string "Aqua" "${PLIST_TEMP}"
/usr/bin/plutil -insert ProgramArguments -array "${PLIST_TEMP}"
/usr/bin/plutil -insert ProgramArguments.0 -string "/usr/bin/open" "${PLIST_TEMP}"
/usr/bin/plutil -insert ProgramArguments.1 -string "${APP_DIR}" "${PLIST_TEMP}"
/usr/bin/plutil -insert RunAtLoad -bool true "${PLIST_TEMP}"
/usr/bin/plutil -insert StandardOutPath -string "${LOGS_DIR}/launchagent.log" "${PLIST_TEMP}"
/usr/bin/plutil -insert StandardErrorPath -string "${LOGS_DIR}/launchagent.error.log" "${PLIST_TEMP}"
/usr/bin/plutil -lint "${PLIST_TEMP}" >/dev/null
chmod 600 "${PLIST_TEMP}"
mv -f "${PLIST_TEMP}" "${PLIST_PATH}"
PLIST_TEMP=""

SERVICE_TARGET="gui/$(id -u)/${PLIST_ID}"
if launchctl print "${SERVICE_TARGET}" >/dev/null 2>&1; then
  launchctl bootout "${SERVICE_TARGET}"
fi

rollback_registration() {
  launchctl bootout "${SERVICE_TARGET}" >/dev/null 2>&1 || true
  rm -f -- "${PLIST_PATH}"
}

if ! launchctl bootstrap "gui/$(id -u)" "${PLIST_PATH}"; then
  rollback_registration
  echo "Failed to register the LaunchAgent." >&2
  exit 1
fi
if ! launchctl enable "${SERVICE_TARGET}"; then
  rollback_registration
  echo "Failed to enable the LaunchAgent." >&2
  exit 1
fi
if ! launchctl print "${SERVICE_TARGET}" >/dev/null; then
  rollback_registration
  echo "LaunchAgent registration could not be verified." >&2
  exit 1
fi

echo "Installed LaunchAgent at ${PLIST_PATH}"
echo "Codex Switcher will start at login and may be opened immediately by launchd."
