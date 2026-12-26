#!/usr/bin/env bash
# Converts a square source image into Resources/AppIcon.icns using the macOS
# icon grid (824–860pt content on a 1024 canvas) with a rounded-square mask
# and transparent corners. Uses AppKit/CoreGraphics via `swift`, so no
# Python/Pillow install is needed.
# Usage: Scripts/make-icon.sh [path/to/icon.jpg]   (default: Resources/ControlTrackpadLogo.jpeg)
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${1:-Resources/ControlTrackpadLogo.jpeg}"
if [[ ! -f "${SRC}" ]]; then
    echo "Source image not found: ${SRC}" >&2
    exit 1
fi
TMPDIR="$(mktemp -d)"
trap 'rm -rf "${TMPDIR}"' EXIT
ICONSET="${TMPDIR}/AppIcon.iconset"
BASE_PNG="${TMPDIR}/base_1024.png"
mkdir -p "${ICONSET}"

swift - "${SRC}" "${BASE_PNG}" << 'SWIFT'
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let srcPath = args[1]
let dstPath = args[2]

guard let image = NSImage(contentsOfFile: srcPath) else {
    FileHandle.standardError.write("Cannot load \(srcPath)\n".data(using: .utf8)!)
    exit(1)
}

let canvas: CGFloat = 1024
let inner: CGFloat = 860
let offset = (canvas - inner) / 2
let radius = inner * 0.2237
let innerRect = NSRect(x: offset, y: offset, width: inner, height: inner)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvas),
    pixelsHigh: Int(canvas),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: rep) else {
    FileHandle.standardError.write("Cannot allocate bitmap context\n".data(using: .utf8)!)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

// Transparent canvas.
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: canvas, height: canvas).fill(using: .copy)

// Rounded-square clip following the macOS icon silhouette.
NSBezierPath(roundedRect: innerRect, xRadius: radius, yRadius: radius).addClip()
image.draw(in: innerRect, from: .zero, operation: .sourceOver, fraction: 1.0)

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write("Cannot encode PNG\n".data(using: .utf8)!)
    exit(1)
}
do {
    try data.write(to: URL(fileURLWithPath: dstPath))
} catch {
    FileHandle.standardError.write("Cannot write \(dstPath): \(error)\n".data(using: .utf8)!)
    exit(1)
}
SWIFT

for s in 16 32 128 256 512; do
    s2=$((s * 2))
    sips -z "${s}"  "${s}"  "${BASE_PNG}" --out "${ICONSET}/icon_${s}x${s}.png" >/dev/null
    sips -z "${s2}" "${s2}" "${BASE_PNG}" --out "${ICONSET}/icon_${s}x${s}@2x.png" >/dev/null
done

iconutil -c icns "${ICONSET}" -o Resources/AppIcon.icns
echo "==> Created Resources/AppIcon.icns"
