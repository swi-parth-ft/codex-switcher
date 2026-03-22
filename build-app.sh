#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRODUCT_NAME="CodexSwitcherMenuBar"
APP_NAME="Codex Switcher"
DIST_DIR="${ROOT_DIR}/dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
INSTALL_DIR="${HOME}/Applications/${APP_NAME}.app"

cd "${ROOT_DIR}"
swift build -c release --product "${PRODUCT_NAME}"
BIN_DIR="$(swift build -c release --product "${PRODUCT_NAME}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/${PRODUCT_NAME}"

mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"
mkdir -p "${DIST_DIR}"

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

mkdir -p "${HOME}/Applications"
rm -rf "${INSTALL_DIR}"
cp -R "${APP_DIR}" "${INSTALL_DIR}"

echo "Built ${APP_DIR}"
echo "Installed ${INSTALL_DIR}"
