#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-debug}
case "$mode" in
 debug) cargo build --locked --bin gitboard ;;
 release) cargo build --locked --release --bin gitboard ;;
 *) exit 2 ;;
esac
app="artifacts/GitBoard.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp "target/$mode/gitboard" "$app/Contents/MacOS/GitBoard"
cp assets/GitBoard.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.onegaop.gitboard.rust</string>
<key>CFBundleName</key><string>GitBoard</string>
<key>CFBundleDisplayName</key><string>GitBoard</string>
<key>CFBundleExecutable</key><string>GitBoard</string>
<key>CFBundleIconFile</key><string>GitBoard.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign -s - --force "$app"
codesign --verify --strict "$app"
