#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="outputs/Relay.app"
mkdir -p "$app/Contents/MacOS" work
version="${1:-0.2.0}"
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Relay</string>
<key>CFBundleIdentifier</key><string>com.isleepforyou.Relay</string>
<key>CFBundleName</key><string>Relay</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Relay streams microphone audio to ElevenLabs while you dictate.</string>
</dict></plist>
EOF
plutil -lint "$app/Contents/Info.plist"
for cpu in arm64 x86_64; do
    xcrun swiftc -parse-as-library -swift-version 5 -O -target "$cpu-apple-macosx13.0" mac/main.swift -o "work/Relay-$cpu"
done
bin="$app/Contents/MacOS/Relay"
lipo -create work/Relay-arm64 work/Relay-x86_64 -output "$bin"
lipo "$bin" -verify_arch arm64 x86_64
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$bin" --check
ditto -c -k --keepParent "$app" outputs/Relay-macOS.zip
