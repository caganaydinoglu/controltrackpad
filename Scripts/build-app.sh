#!/usr/bin/env bash
# Builds ControlTrackpad and packages it as a minimal .app bundle.
# Usage: Scripts/build-app.sh [debug|release]   (default: release)
# Build artifacts go to an external scratch dir so the repo stays clean.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
SCRATCH="${CONTROLTRACKPAD_SCRATCH:-$HOME/Library/Caches/ControlTrackpad-build}"

echo "==> swift build -c ${CONFIG}"
swift build -c "${CONFIG}" --scratch-path "${SCRATCH}"

BIN_PATH="$(swift build -c "${CONFIG}" --scratch-path "${SCRATCH}" --show-bin-path)/ControlTrackpad"
APP="build/ControlTrackpad.app"

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN_PATH}" "${APP}/Contents/MacOS/ControlTrackpad"
cp Resources/Info.plist "${APP}/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "${APP}/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc code signature. NOTE: with ad-hoc signing, macOS treats every rebuild
# as a new binary, so Accessibility / Input Monitoring grants must be repeated
# after each rebuild unless you sign with a stable local certificate.
codesign --force --sign - "${APP}"

echo "==> Done: ${APP}"
echo "    Run with: open ${APP}"
