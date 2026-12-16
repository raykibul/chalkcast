#!/bin/bash
# Mounts a DMG, checks what is inside, and lets a copy of the app test itself in a sandbox, without installing anything.
# Usage: verify-dmg.sh <dmg> [--no-launch]
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
dmg=$1
work=$(mktemp -d)
mount="$work/volume"
copy="$work/Chalkcast.app"
register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

cleanup() {
    if [[ -d "$mount" ]]; then hdiutil detach -quiet "$mount" || hdiutil detach -quiet -force "$mount" || true; fi
    # Otherwise macOS might open the copy instead of the installed app.
    "$register" -u "$copy" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

hdiutil verify -quiet "$dmg"
mkdir "$mount"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg"
[[ "$(readlink "$mount/Applications")" == /Applications ]] || { echo "error: no link to Applications" >&2; exit 1; }
"$scripts/check-app.sh" "$mount/Chalkcast.app"
echo "The DMG has a valid app and a link to Applications"

[[ "${2:-}" == --no-launch ]] && exit 0
ditto "$mount/Chalkcast.app" "$copy"
mkdir "$work/sandbox"
# The app ends itself, also when a test hangs.
open -n -W "$copy" --args --sandbox "$work/sandbox" --self-test "$work/results"
report="$work/results/report.json"
[[ -f "$report" ]] || { echo "error: the app did not start" >&2; exit 1; }
if [[ "$(plutil -extract passed raw "$report")" != true ]]; then
    cp "$report" "$(dirname "$dmg")/self-test-report.json"
    echo "error: the self-test failed; see $(dirname "$dmg")/self-test-report.json" >&2
    exit 1
fi
echo "A copy of the app started and passed its self-test"
skipped=$(plutil -extract contents.skipped raw "$report")
for ((i = 0; i < skipped; i++)); do
    echo "Skipped: $(plutil -extract "contents.skipped.$i.name" raw "$report") ($(plutil -extract "contents.skipped.$i.reason" raw "$report"))"
done
