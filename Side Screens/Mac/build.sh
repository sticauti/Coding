#!/bin/zsh
# Builds Side Screens.app next to this script. Usage: ./build.sh
set -e
cd "${0:A:h}"
SDK=$(env -u SDKROOT xcrun --sdk macosx --show-sdk-path)
A="build/Side Screens.app/Contents"
mkdir -p "$A/MacOS" "$A/Resources"
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos15.0 -import-objc-header src/VirtualDisplay.h \
  src/Video.swift src/Input.swift src/Trust.swift src/Windows.swift src/main.swift -o "$A/MacOS/Side Screens"
cat > "$A/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.sidescreens.mac</string>
<key>CFBundleName</key><string>Side Screens</string>
<key>CFBundleExecutable</key><string>Side Screens</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSScreenCaptureUsageDescription</key><string>Shows your Mac windows on your PC.</string>
</dict></plist>
P
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
codesign --force -s "$ID" "build/Side Screens.app"
codesign --verify --deep --strict "build/Side Screens.app" && echo "built and signed"
