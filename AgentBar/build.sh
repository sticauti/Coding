#!/bin/bash
# Builds build/AgentBar.app. Signing with a stable identity keeps the Accessibility permission across rebuilds.
# Settings: SIGN_ID (the certificate's name; its owner's name or email can be read from the app), BUNDLE_ID, VERSION, and
# NOTARY (a notarytool keychain profile: uploads the app to Apple for approval, then makes build/AgentBar.zip to hand out).
set -euo pipefail
cd "$(dirname "$0")"
A=build/AgentBar.app; mkdir -p $A/Contents/MacOS $A/Contents/Resources build/AppIcon.iconset
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 SettingsLink.swift SettingsModel.swift SettingsView.swift main.swift -o $A/Contents/MacOS/AgentBar
swift icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o $A/Contents/Resources/AppIcon.icns
cat > $A/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>AgentBar</string><key>CFBundleIdentifier</key><string>${BUNDLE_ID:-app.agentbar.mac}</string>
<key>CFBundleExecutable</key><string>AgentBar</string><key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>${VERSION:-4.0}</string>
<key>CFBundleVersion</key><string>1</string><key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/><key>NSAppleEventsUsageDescription</key><string>Lets AgentBar remember which folder each Finder window shows, so it can reopen it.</string><key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# Hardened: other programs can't inject code into it or read its memory. The one entitlement is for asking Finder about folders.
cat > build/e.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><true/></dict></plist>
P
ID="${SIGN_ID:-Apple Development}"; case "$ID" in "Developer ID"*) T=--timestamp;; *) T=--timestamp=none;; esac  # Apple wants a timestamp for apps you give to others
codesign -f -o runtime $T --entitlements build/e.plist -s "$ID" $A
if [ -n "${NOTARY:-}" ]; then
  Z=build/AgentBar.zip; ditto -c -k --keepParent $A $Z; xcrun notarytool submit $Z --keychain-profile "$NOTARY" --wait
  xcrun stapler staple $A; ditto -c -k --keepParent $A $Z
fi
echo "built $PWD/$A"
