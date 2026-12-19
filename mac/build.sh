#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="outputs/Relay.app"
mkdir -p "$app/Contents/MacOS" work
version="${1:-0.8.0}"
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
<key>RelayUpdateKey</key><string>$(tr -d '[:space:]' < mac/update-public.der.b64)</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Relay streams microphone audio to ElevenLabs while you dictate.</string>
</dict></plist>
EOF
plutil -lint "$app/Contents/Info.plist"
bin="$app/Contents/MacOS/Relay"
xcrun swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macosx13.0 mac/main.swift mac/Updates.swift -o "$bin"
test "$(lipo -archs "$bin")" = arm64
if [[ "${SIGN_APPLE:-}" == true ]]; then
    bash -e mac/notarize.sh "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
"$bin" --check
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    /usr/bin/time -l "$bin" --idle-metrics
fi
ditto -c -k --keepParent "$app" outputs/Relay-macOS.zip
