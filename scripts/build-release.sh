#!/bin/bash
# Archives a universal Release build and checks it. The app goes to build/release/Chalkcast.app, its symbols stay in
# build/Chalkcast.xcarchive.
#   build-release.sh                signed for development: runs on this Mac only
#   build-release.sh distribution   signed with Developer ID, ready for notarization
set -euo pipefail
cd "$(dirname "$0")/.."

kind=${1:-development}
archive=build/Chalkcast.xcarchive
app=build/release/Chalkcast.app
settings=()
case $kind in
development) ;;
distribution)
    scripts/check-developer-id.sh
    settings+=("CODE_SIGN_IDENTITY=Developer ID Application" "OTHER_CODE_SIGN_FLAGS=--timestamp")
    ;;
*) echo "Usage: $0 [development|distribution]" >&2; exit 64 ;;
esac

xcodegen generate --quiet
rm -rf "$archive" build/release
xcodebuild -project Chalkcast.xcodeproj -scheme Chalkcast -configuration Release -archivePath "$archive" \
    -derivedDataPath build -destination 'generic/platform=macOS' -quiet ${settings[@]+"${settings[@]}"} archive
mkdir -p build/release
ditto "$archive/Products/Applications/Chalkcast.app" "$app"

scripts/check-app.sh "$app"
echo "Built $app ($(du -sk "$app" | awk '{ printf "%.1f MB", $1 / 1024 }'), signed for $kind)"
