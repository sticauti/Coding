#!/bin/zsh
# Builds Nebula.app and a disk image. Usage: ./build.sh [output folder]
# Signed for this Mac only unless SIGN_ID names a "Developer ID Application" certificate.
set -e
cd "${0:A:h}"
V=1.0
OUT=${1:-$HOME/Library/Caches/coding-builds/nebula-mac}; A="$OUT/Nebula.app"
rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$OUT/dmg"
xcrun metal -O2 -mmacosx-version-min=14.0 src/shaders.metal -o "$A/Contents/Resources/nebula.metallib"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 src/main.swift src/scene.swift src/stars.swift -o "$A/Contents/MacOS/Nebula"
strip -x "$A/Contents/MacOS/Nebula"
swift art/icon.swift art/sky.png "$OUT/AppIcon.iconset"; iconutil -c icns "$OUT/AppIcon.iconset" -o "$A/Contents/Resources/AppIcon.icns"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.nebula-sky.mac</string>
<key>CFBundleName</key><string>Nebula</string>
<key>CFBundleExecutable</key><string>Nebula</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$V</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
if [ -n "$SIGN_ID" ]; then codesign -f -o runtime --timestamp -s "$SIGN_ID" "$A"; else codesign -f -o runtime -s - "$A"; fi
codesign --verify --strict "$A"
rm -rf "$OUT/dmg"; mkdir "$OUT/dmg"; cp -R "$A" "$OUT/dmg/"; ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -quiet -ov -volname Nebula -srcfolder "$OUT/dmg" -format UDZO "$OUT/Nebula-$V.dmg"
echo "built $OUT/Nebula-$V.dmg"
