#!/bin/bash
# Build phase of the app target. Xcode signs only the framework itself, but macOS and notarization want its helper
# programs signed by the same team as the app.
set -euo pipefail

framework="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
[[ -d "$framework" ]] || { echo "error: Sparkle.framework is not in the app"; exit 1; }
version="$framework/Versions/B"

# Only sandboxed apps use these (sparkle-project.org/documentation/sandboxing).
rm -rf "$version/XPCServices" "$framework/XPCServices"

[[ "${CODE_SIGNING_ALLOWED:-YES}" == YES && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]] || exit 0
options=(--force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime)
# Notarization needs Apple's time stamp. Other builds should not depend on the network.
if [[ "${OTHER_CODE_SIGN_FLAGS:-}" == *--timestamp* ]]; then options+=(--timestamp); else options+=(--timestamp=none); fi
codesign "${options[@]}" "$version/Autoupdate"
codesign "${options[@]}" "$version/Updater.app"
codesign "${options[@]}" "$framework"
