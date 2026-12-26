#!/usr/bin/env bash
# Converts a 1024x1024 square image into a macOS Resources/AppIcon.icns file
# with a clean rounded-square (squircle) mask.
# Usage: Scripts/make-icon.sh path/to/icon.jpg
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <source-image>" >&2
    exit 1
fi

SRC="$1"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "${TMPDIR}"' EXIT
ICONSET="${TMPDIR}/AppIcon.iconset"
BASE_PNG="${TMPDIR}/base_1024.png"
mkdir -p "${ICONSET}"

# Apply clean macOS rounded-square mask via Python PIL if available, else plain resize.
python3 - "${SRC}" "${BASE_PNG}" << 'PY' || sips -s format png -z 1024 1024 "${SRC}" --out "${BASE_PNG}" >/dev/null
import sys
from PIL import Image, ImageDraw

src, dst = sys.argv[1], sys.argv[2]
img = Image.open(src).convert("RGBA").resize((1024, 1024), Image.LANCZOS)

size, inner = 1024, 860
offset = (size - inner) // 2
radius = int(inner * 0.2237)

ss = 4
mask_hi = Image.new("L", (inner * ss, inner * ss), 0)
ImageDraw.Draw(mask_hi).rounded_rectangle([0, 0, inner * ss - 1, inner * ss - 1], radius=radius * ss, fill=255)
mask = mask_hi.resize((inner, inner), Image.LANCZOS)

inner_img = img.resize((inner, inner), Image.LANCZOS)
inner_img.putalpha(mask)

canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
canvas.paste(inner_img, (offset, offset), inner_img)
canvas.save(dst, "PNG")
PY

for s in 16 32 128 256 512; do
    s2=$((s * 2))
    sips -z "${s}"  "${s}"  "${BASE_PNG}" --out "${ICONSET}/icon_${s}x${s}.png" >/dev/null
    sips -z "${s2}" "${s2}" "${BASE_PNG}" --out "${ICONSET}/icon_${s}x${s}@2x.png" >/dev/null
done

iconutil -c icns "${ICONSET}" -o Resources/AppIcon.icns
echo "==> Created Resources/AppIcon.icns"
