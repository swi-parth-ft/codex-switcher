#!/usr/bin/env bash

set -euo pipefail

umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRODUCT_NAME="CodexSwitcherMenuBar"
APP_NAME="Codex Switcher"
DIST_DIR="${ROOT_DIR}/dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
INSTALL_DIR="${HOME}/Applications/${APP_NAME}.app"
INSTALL_PARENT="${HOME}/Applications"
BUNDLE_ID="com.codex.switcher.menubar"

require_replaceable_bundle() {
  local bundle_path="$1"

  if [[ -L "${bundle_path}" ]]; then
    echo "Refusing to replace a symbolic link: ${bundle_path}" >&2
    exit 1
  fi
  if [[ -e "${bundle_path}" && ! -d "${bundle_path}" ]]; then
    echo "Refusing to replace a non-directory path: ${bundle_path}" >&2
    exit 1
  fi
  if [[ -d "${bundle_path}" ]]; then
    local info_plist="${bundle_path}/Contents/Info.plist"
    local existing_executable="${bundle_path}/Contents/MacOS/${PRODUCT_NAME}"
    if [[ -L "${info_plist}" || -L "${existing_executable}" || ! -f "${info_plist}" || ! -x "${existing_executable}" ]]; then
      echo "Refusing to replace an incomplete or redirected app bundle: ${bundle_path}" >&2
      exit 1
    fi
    local existing_id
    existing_id="$(/usr/bin/plutil -extract CFBundleIdentifier raw "${info_plist}" 2>/dev/null || true)"
    if [[ "${existing_id}" != "${BUNDLE_ID}" ]]; then
      echo "Refusing to replace an unrecognized app bundle: ${bundle_path}" >&2
      exit 1
    fi
  fi
}

cd "${ROOT_DIR}"
swift build -c release --product "${PRODUCT_NAME}"
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="${BIN_DIR}/${PRODUCT_NAME}"

if [[ ! -x "${BIN_PATH}" ]]; then
  echo "Build did not produce an executable at ${BIN_PATH}" >&2
  exit 1
fi

require_replaceable_bundle "${APP_DIR}"
rm -rf -- "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"

cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${PRODUCT_NAME}"

cat > "${APP_DIR}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>CodexSwitcherMenuBar</string>
  <key>CFBundleIdentifier</key>
  <string>com.codex.switcher.menubar</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Codex Switcher</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

/usr/bin/plutil -lint "${APP_DIR}/Contents/Info.plist" >/dev/null
[[ -x "${APP_DIR}/Contents/MacOS/${PRODUCT_NAME}" ]]

mkdir -p "${INSTALL_PARENT}"
require_replaceable_bundle "${INSTALL_DIR}"
INSTALL_STAGE="$(mktemp -d "${INSTALL_PARENT}/.${PRODUCT_NAME}.XXXXXX")"
cleanup() {
  if [[ -n "${INSTALL_STAGE:-}" && -d "${INSTALL_STAGE}" ]]; then
    rm -rf -- "${INSTALL_STAGE}"
  fi
}
trap cleanup EXIT

cp -R "${APP_DIR}" "${INSTALL_STAGE}/${APP_NAME}.app"
[[ -x "${INSTALL_STAGE}/${APP_NAME}.app/Contents/MacOS/${PRODUCT_NAME}" ]]

rm -rf -- "${INSTALL_DIR}"
mv "${INSTALL_STAGE}/${APP_NAME}.app" "${INSTALL_DIR}"
rmdir "${INSTALL_STAGE}"
INSTALL_STAGE=""

echo "Built ${APP_DIR}"
echo "Installed ${INSTALL_DIR}"
