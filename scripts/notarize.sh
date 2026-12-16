#!/bin/bash
# Builds, notarizes and staples the DMG that people download. Credentials for Apple's notary service come from the
# keychain profile $NOTARY_PROFILE (default "chalkcast"), or from an App Store Connect API key in $NOTARY_KEY (path),
# $NOTARY_KEY_ID and $NOTARY_ISSUER. See docs/releasing.md.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/check-developer-id.sh
if [[ -n "${NOTARY_KEY:-}" ]]; then
    credentials=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
else
    credentials=(--keychain-profile "${NOTARY_PROFILE:-chalkcast}")
fi
# Better now than after the build.
xcrun notarytool history "${credentials[@]}" >/dev/null || {
    echo "error: cannot sign in to the notary service; see docs/releasing.md" >&2
    exit 1
}

scripts/build-release.sh distribution
dmg=$(scripts/make-dmg.sh | tail -1)
result=$(xcrun notarytool submit "$dmg" "${credentials[@]}" --wait --output-format json)
if [[ "$(plutil -extract status raw - <<<"$result")" != Accepted ]]; then
    echo "error: Apple did not accept the app:" >&2
    xcrun notarytool log "$(plutil -extract id raw - <<<"$result")" "${credentials[@]}" >&2
    exit 1
fi
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
scripts/verify-dmg.sh "$dmg" --no-launch
echo "Ready to publish: $dmg"
