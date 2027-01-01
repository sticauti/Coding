#!/bin/zsh
# Builds Side Screens.app outside iCloud and prints where. Usage: ./build.sh (SIGN=<identity> and BUNDLE_ID=<id> to match an installed copy, so macOS keeps its permissions)
set -e
cd "${0:A:h}"
SDK=$(env -u SDKROOT xcrun --sdk macosx --show-sdk-path)
B="$HOME/Library/Caches/coding-builds/side-screens"; rm -rf "$B"
A="$B/Side Screens.app/Contents"
mkdir -p "$A/MacOS" "$A/Resources"
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos15.0 -import-objc-header src/VirtualDisplay.h \
  src/Video.swift src/Input.swift src/Wire.swift src/Link.swift src/Share.swift src/Pairing.swift src/Windows.swift src/main.swift -o "$A/MacOS/Side Screens"
I="$B/icon.iconset"; mkdir -p "$I"; swift icon.swift "$I"; iconutil -c icns "$I" -o "$A/Resources/icon.icns"
cat > "$A/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID:-app.sidescreens.mac}</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundleName</key><string>Side Screens</string>
<key>CFBundleExecutable</key><string>Side Screens</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Lets your paired PC find this Mac on your home network.</string>
<key>NSBonjourServices</key><array><string>_macwindow._tcp</string></array>
<key>NSScreenCaptureUsageDescription</key><string>Shows your Mac windows on your PC.</string>
</dict></plist>
P
codesign --force --options runtime -s "${SIGN:--}" "$B/Side Screens.app"
codesign --verify --deep --strict "$B/Side Screens.app" && echo "built: $B/Side Screens.app"
