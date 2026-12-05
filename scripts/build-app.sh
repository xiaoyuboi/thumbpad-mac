#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ThumbPad"
BUILD_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

BUILD_FLAGS=(-c release)
INSTALL_APP=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL_APP=1 ;;
    --universal) BUILD_FLAGS=(-c release --arch arm64 --arch x86_64) ;;
  esac
done

echo "[1/4] Building release binary..."
cd "$ROOT_DIR"
swift build "${BUILD_FLAGS[@]}"

BIN_PATH="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)/ThumbPadApp"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "[2/4] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp -R "$ROOT_DIR/Sources/ThumbPadApp/Resources/Web" "$RESOURCES_DIR/Web"

# Generate macOS AppIcon.icns from the single-source 1024x1024 icon asset
ICON_SRC="$ROOT_DIR/assets/AppIcon-1024.png"
if [[ ! -f "$ICON_SRC" ]]; then
  ICON_SRC="$ROOT_DIR/ios/ThumbPadIOS/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
fi
if [[ -f "$ICON_SRC" ]]; then
  ICONSET_TMP="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET_TMP"
  swift - "$ICON_SRC" "$ICONSET_TMP" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let srcPath = CommandLine.arguments[1]
let iconsetDir = CommandLine.arguments[2]
guard let srcImg = NSImage(contentsOfFile: srcPath)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Failed to load icon source: \(srcPath)")
}
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func renderMacIcon(px: Int) -> Data {
    let f = CGFloat(px)
    guard let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("CGContext failed") }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Standard macOS Big Sur+ icon grid: ~80.5% body centered with continuous rounded corners + soft drop shadow
    let inset = f * 0.0975
    let body = CGRect(x: inset, y: inset, width: f - inset * 2, height: f - inset * 2)
    let radius = body.width * 0.2237
    let clipPath = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -f * 0.012), blur: f * 0.028, color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.35])!)
    ctx.addPath(clipPath)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0, 0, 0, 1])!)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()
    ctx.draw(srcImg, in: body)
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, px) in specs {
    try! renderMacIcon(px: px).write(to: URL(fileURLWithPath: "\(iconsetDir)/\(name)"))
}
SWIFT
  iconutil -c icns "$ICONSET_TMP" -o "$RESOURCES_DIR/AppIcon.icns"
  rm -rf "$(dirname "$ICONSET_TMP")"
fi

# Localized display name so Finder, Spotlight, and System Settings show "手标"
# while keeping bundle path & identifier stable (preserving macOS Accessibility permission).
for lproj in zh-Hans.lproj en.lproj Base.lproj; do
  mkdir -p "$RESOURCES_DIR/$lproj"
  cat > "$RESOURCES_DIR/$lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleDisplayName" = "手标";
"CFBundleName" = "手标";
STRINGS
done

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>ThumbPad</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.thumbpad.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>手标</string>
  <key>CFBundleDisplayName</key>
  <string>手标</string>
  <key>LSHasLocalizedDisplayName</key>
  <true/>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>手标需要使用本地网络接收同一局域网 Wi-Fi 中 iPhone 发来的触控操作。</string>
  <key>NSBonjourServices</key>
  <array>
    <string>_thumbpad._tcp</string>
  </array>
</dict>
</plist>
PLIST

echo "[3/4] Code signing $APP_BUNDLE..."
SIGN_ID="${THUMBPAD_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  # Pick first valid Apple Development identity so macOS Accessibility (TCC) stays intact across rebuilds.
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}' || true)"
fi

if [[ -n "$SIGN_ID" && "$SIGN_ID" != "-" ]]; then
  echo "Signing with identity: $SIGN_ID"
  codesign --force --deep --sign "$SIGN_ID" --options runtime --identifier "com.thumbpad.mac" "$APP_BUNDLE" 2>/dev/null \
    || codesign --force --deep --sign "$SIGN_ID" --identifier "com.thumbpad.mac" "$APP_BUNDLE"
else
  echo "Using ad-hoc signature."
  codesign --force --deep --sign - --identifier "com.thumbpad.mac" "$APP_BUNDLE"
fi

echo "[4/4] Done: $APP_BUNDLE"
if [[ "$INSTALL_APP" == "1" ]]; then
  echo "Installing to /Applications/$APP_NAME.app..."
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
  echo "Installed: /Applications/$APP_NAME.app"
fi
