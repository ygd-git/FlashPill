#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="FlashPill"
BUNDLE_ID="com.notchreplay.app"
BUILD_CONFIG="release"
RUN_AFTER_BUILD=false
INSTALL_TO_APPS=false

for arg in "$@"; do
  case "$arg" in
    --debug)
      BUILD_CONFIG="debug"
      ;;
    --run)
      RUN_AFTER_BUILD=true
      ;;
    --install)
      INSTALL_TO_APPS=true
      ;;
    *)
      echo "Unknown option: $arg"
      echo "Usage: $0 [--debug] [--run] [--install]"
      exit 1
      ;;
  esac
done

echo "==> Building ${APP_NAME} (${BUILD_CONFIG})..."
cd "${ROOT_DIR}"
swift build -c "${BUILD_CONFIG}"

BIN_PATH="${ROOT_DIR}/.build/${BUILD_CONFIG}/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Binary not found at ${BIN_PATH}" >&2
  exit 1
fi

DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${ROOT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"

# Always render from source. Older checkouts may still contain an ignored legacy icon.
swift "${ROOT_DIR}/Scripts/generate_icon.swift" "${RESOURCES_DIR}/AppIcon.icns"

# Never use private signing identities in a portable build. Preserve the local
# signing identity on this Mac even if an Apple Development cert is added later.
SIGN_IDENTITY=""
case "${FLASHPILL_SIGNING:-auto}" in
  adhoc) ;;
  auto|local)
    SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
    if [[ -z "${SIGN_IDENTITY}" ]]; then
      IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
      SIGN_IDENTITY="$(awk -F'"' '$2 == "NotchReplay Local" {print $2; exit}' <<<"${IDENTITIES}")"
      if [[ -z "${SIGN_IDENTITY}" && "${FLASHPILL_SIGNING:-auto}" == local ]]; then
        echo "No trusted local signing identity. Refusing ad hoc fallback." >&2
        exit 1
      fi
      if [[ -z "${SIGN_IDENTITY}" ]]; then
        SIGN_IDENTITY="$(awk -F'"' '$2 ~ /^Apple Development:/ {print $2; exit}' <<<"${IDENTITIES}")"
      fi
    fi
    ;;
  *) echo "FLASHPILL_SIGNING must be auto, local or adhoc" >&2; exit 2 ;;
esac

if [[ -n "${SIGN_IDENTITY}" ]]; then
  # A local build should not silently switch users to the ad hoc update channel.
  /usr/libexec/PlistBuddy -c 'Add :FlashPillLocalBuild bool true' "${CONTENTS_DIR}/Info.plist"
  echo "==> Signing with identity: ${SIGN_IDENTITY}"
  codesign --force --options runtime --entitlements "${ROOT_DIR}/Resources/NotchReplay.entitlements" --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
else
  echo "==> Signing with ad-hoc signature (set CODESIGN_IDENTITY to preserve macOS Screen Recording permission across rebuilds)"
  codesign --force --entitlements "${ROOT_DIR}/Resources/NotchReplay.entitlements" --sign - --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
fi

codesign --verify --strict "${APP_BUNDLE}"
echo "==> Built: ${APP_BUNDLE}"

if [[ "${RUN_AFTER_BUILD}" == true || "${INSTALL_TO_APPS}" == true ]]; then
  if pgrep -x NotchReplay >/dev/null; then
    echo "Save any needed replay and quit NotchReplay before starting FlashPill." >&2
    exit 1
  fi
fi

if [[ "${INSTALL_TO_APPS}" == true ]]; then
  DEST_APP="/Applications/${APP_NAME}.app"
  echo "==> Installing to ${DEST_APP}..."
  pkill -x "${APP_NAME}" 2>/dev/null || true
  rm -rf "${DEST_APP}"
  cp -R "${APP_BUNDLE}" "${DEST_APP}"
  APP_BUNDLE="${DEST_APP}"
  echo "==> Installed: ${DEST_APP}"
fi

if [[ "${RUN_AFTER_BUILD}" == true ]]; then
  echo "==> Launching ${APP_BUNDLE}..."
  pkill -x "${APP_NAME}" 2>/dev/null || true
  sleep 0.3
  open "${APP_BUNDLE}"
fi
