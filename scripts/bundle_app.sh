#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="GitBoard"
BUNDLE_DIR="${GITBOARD_BUNDLE_DIR:-/Applications}"
APP_BUNDLE="${BUNDLE_DIR%/}/${APP_NAME}.app"
BUILD_BIN="${ROOT_DIR}/.build/release/${APP_NAME}"
ICON_SOURCE="${ROOT_DIR}/Resources/AppIconSource.jpg"
PREVIEW_OUT="${1:-}"

echo "=== 1. Building Release binary (arm64 native) ==="
cd "$ROOT_DIR"
swift build -c release

echo "=== 2. Generating Apple HIG Squircle AppIcon.icns (Nano Banana 3 source) ==="
TMP_ICON_DIR=$(mktemp -d)
ICONSET="${TMP_ICON_DIR}/AppIcon.iconset"
mkdir -p "$ICONSET"

swift - "$ICONSET" "$ICON_SOURCE" "$PREVIEW_OUT" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let iconsetPath = CommandLine.arguments[1]
let iconSourcePath = CommandLine.arguments[2]
let previewOutPath = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : ""

guard let srcNSImage = NSImage(contentsOfFile: iconSourcePath),
      let srcCGImage = srcNSImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    fputs("ERROR: Failed to load icon source at \(iconSourcePath)\n", stderr)
    exit(1)
}

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r/255.0, g/255.0, b/255.0, a])!
}

func renderIcon(px: Int) -> Data? {
    let s = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // Official Apple HIG macOS icon grid: ~81% inner squircle (9.6% margin) with 22.8% continuous corner radius
    let inset = s * 0.096
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerR = cardRect.width * 0.228
    let squircle = CGPath(roundedRect: cardRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

    // 1. Authentic Apple HIG ambient downward shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.022), blur: s * 0.044, color: srgb(6, 8, 22, 0.44))
    ctx.addPath(squircle)
    ctx.setFillColor(srgb(16, 18, 36))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip Nano Banana 3 full-bleed artwork cleanly inside the squircle (slight 2% zoom to eliminate any edge artifact)
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bleed = cardRect.width * 0.015
    let drawRect = cardRect.insetBy(dx: -bleed, dy: -bleed)
    ctx.draw(srcCGImage, in: drawRect)

    // 3. Subtle top-left glass specular inner rim highlight (Apple Sequoia glass feel)
    let rimInset = max(0.6, s * 0.0045)
    let rimRect = cardRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: max(1, cornerR - rimInset), cornerHeight: max(1, cornerR - rimInset), transform: nil)
    let strokedRim = rimPath.copy(strokingWithWidth: max(0.9, s * 0.010), lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.addPath(strokedRim)
    ctx.clip()
    if let rimGrad = CGGradient(
        colorsSpace: cs,
        colors: [srgb(255, 255, 255, 0.40), srgb(255, 255, 255, 0.10), srgb(255, 255, 255, 0.02)] as CFArray,
        locations: [0.0, 0.45, 1.0]
    ) {
        ctx.drawLinearGradient(
            rimGrad,
            start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
            options: []
        )
    }

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

for (px, name) in sizes {
    if let png = renderIcon(px: px) {
        let dest = URL(fileURLWithPath: iconsetPath).appendingPathComponent(name)
        try png.write(to: dest)
        if !previewOutPath.isEmpty && name == "icon_512x512.png" {
            try png.write(to: URL(fileURLWithPath: previewOutPath))
        }
    }
}
SWIFT

iconutil -c icns "$ICONSET" -o "${TMP_ICON_DIR}/AppIcon.icns"

echo "=== 3. Assembling ${APP_BUNDLE} ==="
if [[ "$APP_BUNDLE" == "/Applications/${APP_NAME}.app" ]]; then
    osascript -e "quit app \"${APP_NAME}\"" 2>/dev/null || true
    pkill -x "${APP_NAME}" 2>/dev/null || true
    sleep 0.5
fi
rm -rf "$APP_BUNDLE"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp "$BUILD_BIN" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${TMP_ICON_DIR}/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
rm -rf "$TMP_ICON_DIR"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>GitBoard</string>
    <key>CFBundleDisplayName</key>
    <string>GitBoard</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.onegaop.gitboard</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>GitBoard</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>io.github.onegaop.gitboard.board-item</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
        </dict>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE"
touch "$APP_BUNDLE"
if [[ "$APP_BUNDLE" == "/Applications/${APP_NAME}.app" ]]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true
fi
echo "=== DONE: ${APP_BUNDLE} ==="
du -sh "$APP_BUNDLE"
