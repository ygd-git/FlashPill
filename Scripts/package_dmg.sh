#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="FlashPill"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/Resources/Info.plist")"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}.dmg"

"${ROOT_DIR}/Scripts/build_app.sh"

if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "Error: App bundle missing at ${APP_BUNDLE}" >&2
  exit 1
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}_dmg.XXXXXX")"
trap 'rm -rf "${STAGING_DIR}"' EXIT

ditto --noextattr --noqtn "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
cp "${ROOT_DIR}/LICENSE" "${STAGING_DIR}/LICENSE.txt"
ln -s /Applications "${STAGING_DIR}/Applications"

rm -f "${DMG_PATH}"
echo "==> Creating DMG installer: ${DMG_PATH}..."
hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${STAGING_DIR}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DMG_PATH}" >/dev/null

echo "==> Verifying DMG..."
hdiutil verify "${DMG_PATH}" >/dev/null
codesign --verify --deep --strict "${APP_BUNDLE}"

ls -lh "${DMG_PATH}"
echo "==> Ready: ${DMG_PATH}"
