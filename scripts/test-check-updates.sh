#!/bin/bash
# Tests check-updates.sh.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# expect <passes|fails> <name> <feed> <key> [UPDATES]
expect() {
    local plist="$work/Info.plist" result=passes
    plutil -create xml1 "$plist"
    plutil -insert SUFeedURL -string "$3" "$plist"
    plutil -insert SUPublicEDKey -string "$4" "$plist"
    UPDATES="${5:-}" ./check-updates.sh "$plist" 2>/dev/null || result=fails
    [[ $result == "$1" ]] || { echo "error: $2: $result, expected $1" >&2; failures=$((failures + 1)); }
}

feed=https://example.com/appcast.xml
key=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo= # from RFC 8032
expect passes "feed and key" "$feed" "$key"
expect fails "nothing set" "" ""
expect passes "nothing set, updates off" "" "" off
expect fails "nothing set, other value" "" "" on
expect fails "no key" "$feed" ""
expect fails "no feed" "" "$key"
expect fails "unencrypted feed" http://example.com/appcast.xml "$key"
expect fails "feed without a host" https:///appcast.xml "$key"
expect fails "key with a missing character" "$feed" "${key:1}"
expect fails "key with a wrong character" "$feed" "${key/Y/-}"
echo '<plist version="1.0"><dict/></plist>' > "$work/empty.plist"
if ./check-updates.sh "$work/empty.plist" 2>/dev/null; then echo "error: keys left out: passes" >&2; failures=$((failures + 1)); fi
if ((failures > 0)); then exit 1; fi
echo "check-updates.sh works"
