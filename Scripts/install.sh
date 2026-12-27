#!/usr/bin/env bash
# One-command installer for ControlTrackpad.
#
# Downloads the latest GitHub release (zip + checksums.txt), verifies the
# SHA-256 checksum, installs ControlTrackpad.app into /Applications (or
# ~/Applications when /Applications is not writable), removes the quarantine
# flag (the app is ad-hoc signed and not notarized) and launches it.
#
# Usage:
#   curl -fsSL https://github.com/caganaydinoglu/controltrackpad/releases/latest/download/install.sh | bash
set -euo pipefail

REPO="caganaydinoglu/controltrackpad"
BUNDLE="ControlTrackpad.app"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

echo "==> Finding latest ControlTrackpad release…"
API="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest")"
VERSION="$(printf '%s' "${API}" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
if [[ -z "${VERSION}" ]]; then
    echo "error: could not determine the latest release" >&2
    exit 1
fi
ZIP_NAME="ControlTrackpad-${VERSION#v}.zip"
BASE="https://github.com/${REPO}/releases/download/${VERSION}"

echo "==> Downloading ${ZIP_NAME} (${VERSION})…"
curl -fL --progress-bar "${BASE}/${ZIP_NAME}" -o "${TMP}/${ZIP_NAME}"
curl -fsSL "${BASE}/checksums.txt" -o "${TMP}/checksums.txt"

echo "==> Verifying checksum…"
EXPECTED="$(awk -v f="${ZIP_NAME}" '$2 == f || $2 == "*"f {print $1}' "${TMP}/checksums.txt")"
if [[ -z "${EXPECTED}" ]]; then
    echo "error: checksum for ${ZIP_NAME} missing in release" >&2
    exit 1
fi
ACTUAL="$(shasum -a 256 "${TMP}/${ZIP_NAME}" | awk '{print $1}')"
if [[ "${ACTUAL}" != "${EXPECTED}" ]]; then
    echo "error: checksum mismatch (expected ${EXPECTED}, got ${ACTUAL})" >&2
    exit 1
fi

echo "==> Extracting…"
ditto -x -k "${TMP}/${ZIP_NAME}" "${TMP}/extract"
if [[ ! -d "${TMP}/extract/${BUNDLE}" ]]; then
    echo "error: ${BUNDLE} not found in archive" >&2
    exit 1
fi

if [[ -n "${CONTROLTRACKPAD_INSTALL_DIR:-}" ]]; then
    DEST="${CONTROLTRACKPAD_INSTALL_DIR}"
    mkdir -p "${DEST}"
elif [[ ! -w "/Applications" ]]; then
    DEST="${HOME}/Applications"
    mkdir -p "${DEST}"
else
    DEST="/Applications"
fi
if [[ -d "${DEST}/${BUNDLE}" ]]; then
    echo "==> Replacing existing ${DEST}/${BUNDLE}"
    rm -rf "${DEST}/${BUNDLE}"
fi
echo "==> Installing to ${DEST}/${BUNDLE}…"
cp -R "${TMP}/extract/${BUNDLE}" "${DEST}/${BUNDLE}"

# Ad-hoc signed builds are not notarized; clear the download quarantine so the
# app can be opened without the "unidentified developer" dance.
xattr -dr com.apple.quarantine "${DEST}/${BUNDLE}" 2>/dev/null || true

if [[ "${CONTROLTRACKPAD_NO_LAUNCH:-0}" != "1" ]]; then
    echo "==> Launching ControlTrackpad…"
    open "${DEST}/${BUNDLE}"
fi

cat <<'EOF'

ControlTrackpad is installed. Next steps:
  1. Grant Accessibility and Input Monitoring when prompted (System Settings → Privacy & Security).
  2. Restart the app after granting Input Monitoring if the trackpad does not respond yet.
  3. Hold Control (⌃) and touch the trackpad: left = brightness, right = volume,
     top = action bar, bottom = media seek, center = draw a gesture.

Thanks for trying ControlTrackpad! — Çağan Aydınoğlu
EOF
