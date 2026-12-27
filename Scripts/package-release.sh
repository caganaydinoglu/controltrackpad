#!/usr/bin/env bash
# Packages an already built build/ControlTrackpad.app into release artifacts:
#   dist/ControlTrackpad-<version>.zip
#   dist/ControlTrackpad-<version>.dmg
#   dist/checksums.txt
# Usage: Scripts/package-release.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/ControlTrackpad.app"
if [[ ! -d "${APP}" ]]; then
    echo "error: ${APP} not found; run Scripts/build-app.sh first" >&2
    exit 1
fi

VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")}"
DIST="dist"
ZIP="${DIST}/ControlTrackpad-${VERSION}.zip"
DMG="${DIST}/ControlTrackpad-${VERSION}.dmg"

echo "==> Packaging ControlTrackpad ${VERSION}"
rm -rf "${DIST}"
mkdir -p "${DIST}"

# ditto preserves bundles, signatures and symlinks exactly.
ditto -c -k --keepParent "${APP}" "${ZIP}"

# DMG with the app and an Applications drop target.
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
cp -R "${APP}" "${STAGE}/ControlTrackpad.app"
ln -s /Applications "${STAGE}/Applications"
hdiutil create -quiet -volname "ControlTrackpad" -srcfolder "${STAGE}" -ov -format UDZO "${DMG}"

# Checksums for the installer and manual downloads.
(
    cd "${DIST}"
    shasum -a 256 "ControlTrackpad-${VERSION}.zip" "ControlTrackpad-${VERSION}.dmg" > checksums.txt
)

echo "==> Artifacts"
ls -lh "${ZIP}" "${DMG}" "${DIST}/checksums.txt"
