#!/bin/bash
# Builds Chalkcast from source on this Mac and puts it in Applications. For as long as there is no notarized download.
#
#   curl -fsSL https://raw.githubusercontent.com/raykibul/chalkcast/main/scripts/install.sh | bash
#
# Needs macOS 15 or later and Xcode 16 or later (the full app, not only the command line tools). Installs XcodeGen
# with Homebrew if it is missing. Running it again updates Chalkcast to the newest source.
#
# The app is signed for this Mac only ("ad hoc"). macOS opens it without a Gatekeeper warning, because it was built
# here, but asks again for Screen Recording, Camera and Microphone after each update, since the signature changes.
#
# Options, as environment variables:
#   CHALKCAST_REF=<branch or tag>   build another version than main
#   CHALKCAST_APPS=<folder>         install somewhere else than /Applications (or ~/Applications if that isn't writable)
set -euo pipefail

repository=https://github.com/raykibul/chalkcast.git
ref=${CHALKCAST_REF:-main}

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
fail() {
    printf '\033[31mError:\033[0m %s\n' "$*" >&2
    exit 1
}

# --- Checks -----------------------------------------------------------------------------------------------------------

[[ $(uname -s) == Darwin ]] || fail "Chalkcast is a Mac app. Run this on a Mac."

macos=$(sw_vers -productVersion)
[[ ${macos%%.*} -ge 15 ]] || fail "Chalkcast needs macOS 15 Sequoia or later. This Mac has macOS $macos."

developer=$(xcode-select -p 2>/dev/null || true)
if [[ -z $developer || $developer == */CommandLineTools ]] || ! xcodebuild -version >/dev/null 2>&1; then
    fail "Chalkcast needs Xcode 16 or later, the full app from the App Store. Install it, open it once, then run:
    sudo xcode-select -s /Applications/Xcode.app
and run this script again."
fi
xcode=$(xcodebuild -version | awk 'NR == 1 { print $2 }')
[[ ${xcode%%.*} -ge 16 ]] || fail "Chalkcast needs Xcode 16 or later. This Mac has Xcode $xcode."

if ! command -v xcodegen >/dev/null; then
    command -v brew >/dev/null || fail "Chalkcast needs XcodeGen. Install Homebrew from https://brew.sh, or XcodeGen from https://github.com/yonaskolb/XcodeGen, and run this script again."
    say "Installing XcodeGen with Homebrew"
    brew install xcodegen
fi
command -v git >/dev/null || fail "Chalkcast needs git, which comes with Xcode."

if pgrep -xq Chalkcast; then
    fail "Chalkcast is running. Quit it from its menu bar icon, then run this script again."
fi

# --- Build ------------------------------------------------------------------------------------------------------------

work=$(mktemp -d "${TMPDIR:-/tmp}/chalkcast.XXXXXX")
trap 'rm -rf "$work"' EXIT

say "Downloading the Chalkcast source ($ref)"
git clone --quiet --depth 1 --branch "$ref" "$repository" "$work/source"
cd "$work/source"

say "Building Chalkcast. This takes a few minutes the first time."
xcodegen generate --quiet
# Signed "to run locally": no Apple Developer account is needed. Without the hardened runtime, the frameworks inside
# need no signature from the same team either.
xcodebuild -project Chalkcast.xcodeproj -scheme Chalkcast -configuration Release \
    -derivedDataPath "$work/build" -destination 'platform=macOS' -quiet \
    ONLY_ACTIVE_ARCH=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO \
    build
built="$work/build/Build/Products/Release/Chalkcast.app"
[[ -d $built ]] || fail "The build finished, but Chalkcast.app is not where it should be."

# --- Install ----------------------------------------------------------------------------------------------------------

if [[ -n ${CHALKCAST_APPS:-} ]]; then
    apps=$CHALKCAST_APPS
elif [[ -w /Applications ]]; then
    apps=/Applications
else
    apps="$HOME/Applications"
fi
mkdir -p "$apps"
target="$apps/Chalkcast.app"

say "Installing in $apps"
if [[ -d $target ]]; then
    # Only ever an app bundle named Chalkcast.app, never the folder that holds it.
    [[ $(basename "$target") == Chalkcast.app ]] || fail "Unexpected install location: $target"
    rm -rf "$target"
fi
ditto "$built" "$target"

say "Chalkcast is installed. Opening it now; it lives in the menu bar."
open "$target"
