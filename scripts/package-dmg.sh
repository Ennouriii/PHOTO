#!/usr/bin/env bash
# Builds PHOTO.app (Release, arm64) and packs it into a DMG with an
# Applications shortcut. Used by CI (artifact validation on every push)
# and by the tag-triggered release workflow (VERSION from the git tag).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
BUILD_DIR="${BUILD_DIR:-build/package}"
DMG_NAME="PHOTO-${VERSION}-arm64.dmg"
APP_PATH="${BUILD_DIR}/Build/Products/Release/PHOTO.app"

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}/dmgroot"

echo "Building PHOTO.app (Release, arm64) version ${VERSION}…"
xcodebuild build \
  -project PHOTO.xcodeproj \
  -scheme PHOTO \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${BUILD_DIR}" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES

test -d "${APP_PATH}" || { echo "error: built app not found at ${APP_PATH}" >&2; exit 1; }

ditto "${APP_PATH}" "${BUILD_DIR}/dmgroot/PHOTO.app"
ln -s /Applications "${BUILD_DIR}/dmgroot/Applications"

DMG_PATH="${BUILD_DIR}/${DMG_NAME}"
hdiutil create -volname "PHOTO" -srcfolder "${BUILD_DIR}/dmgroot" -ov -format UDZO "${DMG_PATH}"
hdiutil verify "${DMG_PATH}"

codesign --verify --deep --strict "${APP_PATH}" \
  || echo "warning: ad-hoc codesign verification reported issues (CI uses ad-hoc signing)"

ls -lh "${DMG_PATH}"
echo "DMG_PATH=${DMG_PATH}"
