#!/bin/bash
# Packs build/release/Chalkcast.app into a DMG with a link to Applications, and prints its path on the last line.
# Without Developer ID the name ends in "-development", so that nobody publishes it by mistake.
set -euo pipefail
cd "$(dirname "$0")/.."

app=build/release/Chalkcast.app
[[ -d "$app" ]] || { echo "error: $app is missing; run make release" >&2; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
authority=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
suffix=-development
[[ "$authority" == "Developer ID Application:"* ]] && suffix=
dmg="build/Chalkcast-$version$suffix.dmg"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/content"
ditto "$app" "$work/content/Chalkcast.app"
ln -s /Applications "$work/content/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname Chalkcast -srcfolder "$work/content" -fs APFS -format ULMO "$dmg"
if [[ -z "$suffix" ]]; then
    # The authority may be ambiguous by name, so use the fingerprint of the certificate that signed the app.
    codesign -d --extract-certificates="$work/certificate" "$app" 2>/dev/null
    identity=$(openssl x509 -inform DER -in "$work/certificate0" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
    codesign --sign "$identity" --timestamp "$dmg"
fi
echo "Built a DMG of $(stat -f %z "$dmg" | awk '{ printf "%.1f MB", $1 / 1000000 }')"
echo "$dmg"
