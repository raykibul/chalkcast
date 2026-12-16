#!/bin/bash
# Stops with an explanation if the certificate for distribution outside the App Store is missing.
set -euo pipefail
team=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' "$(dirname "$0")/../project.yml")
if security find-identity -v -p codesigning | grep -q "Developer ID Application: .*($team)"; then exit 0; fi
cat >&2 <<END
error: There is no "Developer ID Application" certificate for team $team on this Mac.

Apps that people download have to be signed with it and notarized by Apple. It needs a paid Apple Developer
membership; the Account Holder creates it in Xcode > Settings > Accounts > Manage Certificates.
docs/releasing.md lists all steps. Until then, "make dmg" builds a DMG that is signed for development.
END
exit 1
