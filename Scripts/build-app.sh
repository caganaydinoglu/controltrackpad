#!/usr/bin/env bash
# Builds ControlTrackpad and packages it as a minimal .app bundle.
# Usage: Scripts/build-app.sh [debug|release]   (default: release)
#
# Environment:
#   CONTROLTRACKPAD_SCRATCH    external build cache dir (repo stays clean)
#   CONTROLTRACKPAD_UNIVERSAL  1 = arm64 + x86_64 universal binary (default 0)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
SCRATCH="${CONTROLTRACKPAD_SCRATCH:-$HOME/Library/Caches/ControlTrackpad-build}"
UNIVERSAL="${CONTROLTRACKPAD_UNIVERSAL:-0}"
APP="build/ControlTrackpad.app"
TMP_BIN="$(mktemp -d)"
trap 'rm -rf "${TMP_BIN}"' EXIT

if [[ "${UNIVERSAL}" == "1" ]]; then
    echo "==> swift build -c ${CONFIG} (arm64)"
    swift build -c "${CONFIG}" --scratch-path "${SCRATCH}-arm64"
    ARM_BIN="$(swift build -c "${CONFIG}" --scratch-path "${SCRATCH}-arm64" --show-bin-path)/ControlTrackpad"

    echo "==> swift build -c ${CONFIG} (x86_64)"
    X86_TRIPLE="x86_64-apple-macosx13.0"
    swift build -c "${CONFIG}" --triple "${X86_TRIPLE}" --scratch-path "${SCRATCH}-x86_64"
    X86_BIN="$(swift build -c "${CONFIG}" --triple "${X86_TRIPLE}" --scratch-path "${SCRATCH}-x86_64" --show-bin-path)/ControlTrackpad"

    echo "==> lipo -create (universal)"
    lipo -create "${ARM_BIN}" "${X86_BIN}" -output "${TMP_BIN}/ControlTrackpad"
    BIN_PATH="${TMP_BIN}/ControlTrackpad"
else
    echo "==> swift build -c ${CONFIG}"
    swift build -c "${CONFIG}" --scratch-path "${SCRATCH}"
    BIN_PATH="$(swift build -c "${CONFIG}" --scratch-path "${SCRATCH}" --show-bin-path)/ControlTrackpad"
fi

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN_PATH}" "${APP}/Contents/MacOS/ControlTrackpad"
cp Resources/Info.plist "${APP}/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "${APP}/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc code signature with the hardened runtime. NOTE: with ad-hoc signing,
# macOS treats every rebuild as a new binary, so Accessibility / Input
# Monitoring grants must be repeated after each rebuild unless you sign with
# a stable local certificate.
codesign --force --sign - --options runtime "${APP}"

echo "==> Done: ${APP}"
echo "    Run with: open ${APP}"
