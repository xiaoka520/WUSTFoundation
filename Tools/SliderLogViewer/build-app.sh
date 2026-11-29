#!/bin/bash
set -euo pipefail
VIEWER_DIR="$(cd "$(dirname "$0")" && pwd)"
# Use the full Xcode SDK when available; do not change the system selection.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build --package-path "$VIEWER_DIR" -c release
BIN_DIR="$(swift build --package-path "$VIEWER_DIR" -c release --show-bin-path)"
APP="$VIEWER_DIR/dist/WUSTLogViewer.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SliderLogViewer" "$APP/Contents/MacOS/SliderLogViewer"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>cn.wustfoundation.slider-log-viewer</string>
<key>CFBundleName</key><string>WUSTLogViewer</string>
<key>CFBundleDisplayName</key><string>WUST 轨迹日志查看器</string>
<key>CFBundleExecutable</key><string>SliderLogViewer</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>WUST trajectory log</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>CFBundleTypeExtensions</key><array><string>log</string><string>json</string></array>
</dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
printf '%s\n' "$APP"
