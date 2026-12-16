#!/bin/bash
# Fails if the app could not find updates, by the same rules as `UpdateFeed` in AppShell. Such copies can never learn about
# a newer version. UPDATES=off publishes them anyway. Usage: check-updates.sh <Info.plist>
set -euo pipefail
if [[ "${UPDATES:-}" == off ]]; then
    echo "warning: UPDATES=off: people who install this version will not be told about newer ones" >&2
    exit 0
fi
value() { plutil -extract "$1" raw -o - "$2" 2>/dev/null || true; }
fail() {
    echo "error: $1 in project.yml. Without it copies of this version can never be updated." >&2
    echo "See docs/releasing.md, or set UPDATES=off to publish without updates." >&2
    exit 1
}
url='^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[^[:space:]]*)?$'
# 32 bytes in Base64.
key='^[A-Za-z0-9+/]{43}=$'
[[ "$(value SUFeedURL "$1")" =~ $url ]] || fail "SUFeedURL is not an https address"
[[ "$(value SUPublicEDKey "$1")" =~ $key ]] || fail "SUPublicEDKey is not an Ed25519 public key"
