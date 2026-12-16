#!/bin/bash
# Checks signature, architectures and entitlements of a Release build. Usage: check-app.sh <app>
set -euo pipefail
app=$1
fail() { echo "error: $app: $1" >&2; exit 1; }

codesign --verify --deep --strict "$app" || fail "the signature is not valid"
team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
for code in "$app" "$sparkle" "$sparkle/Autoupdate" "$sparkle/Updater.app"; do
    details=$(codesign -dv "$code" 2>&1)
    grep -q "^TeamIdentifier=$team$" <<<"$details" || fail "${code##*/} is signed by another team"
    grep -q 'flags=.*runtime' <<<"$details" || fail "${code##*/} has no hardened runtime"
done
for binary in "$app/Contents/MacOS/Chalkcast" "$sparkle/Sparkle"; do
    [[ "$(lipo -archs "$binary" | tr ' ' '\n' | sort | xargs)" == "arm64 x86_64" ]] || fail "${binary##*/} is not universal"
done
entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null)
for name in device.camera device.audio-input; do
    grep -q "com.apple.security.$name" <<<"$entitlements" || fail "the entitlement $name is missing"
done
if grep -q get-task-allow <<<"$entitlements"; then fail "debuggers may attach, which notarization refuses"; fi
# Only these get published.
if codesign -dvv "$app" 2>&1 | grep -q '^Authority=Developer ID Application:'; then
    "$(dirname "$0")/check-updates.sh" "$app/Contents/Info.plist"
fi
