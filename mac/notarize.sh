#!/bin/bash
# Run only on an ephemeral macOS Actions runner.
app="$1"
[[ "$GITHUB_ACTIONS" == true ]]
set -euo pipefail
: "${APPLE_CERT_BASE64:?}" "${APPLE_CERT_PASSWORD:?}" "${APPLE_ID:?}" "${APPLE_TEAM_ID:?}" "${APPLE_APP_PASSWORD:?}"
tmp=$(mktemp -d)
kc="$tmp/relay.keychain-db"
pw=$(openssl rand -hex 24)
trap 'security delete-keychain "$kc" >/dev/null 2>&1 || true; rm -f "$tmp/identity.p12" "$tmp/submit.zip"' EXIT
security create-keychain -p "$pw" "$kc"
security unlock-keychain -p "$pw" "$kc"
security list-keychains -d user -s "$kc" "$HOME/Library/Keychains/login.keychain-db"
printf %s "$APPLE_CERT_BASE64" | base64 -D > "$tmp/identity.p12"
security import "$tmp/identity.p12" -k "$kc" -P "$APPLE_CERT_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$kc" >/dev/null
identity=$(security find-identity -v -p codesigning "$kc" | awk '/Developer ID Application:/{print $2;exit}')
test -n "$identity"
codesign --force --sign "$identity" --options runtime --timestamp --entitlements mac/audio.plist "$app"
ditto -c -k --keepParent "$app" "$tmp/submit.zip"
xcrun notarytool submit "$tmp/submit.zip" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute "$app"
