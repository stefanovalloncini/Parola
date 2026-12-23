#!/bin/bash
# Run by Xcode for a Release build of the app: builds parola and parola-mcp from ParolaCore at the same commit,
# puts them in Contents/Helpers, signs them as the app is signed and checks that they answer --version.
set -euo pipefail

[ "${CONFIGURATION:-}" = Release ] || exit 0

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
HELPERS="$APP/Contents/Helpers"
SCRATCH="$OBJROOT/ParolaHelpers"

# Xcode's build settings are in the environment, and swift build would read some of them as its own.
swift_clean_env() {
  env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" DEVELOPER_DIR="${DEVELOPER_DIR:-}" \
    xcrun swift "$@"
}
swift_build() {
  swift_clean_env build --package-path "$ROOT/ParolaCore" --scratch-path "$SCRATCH" -c release "$@"
}

# SwiftPM can't move on from a checkout older than the traits the manifest asks for, so a failed resolve starts over.
swift_clean_env package --package-path "$ROOT/ParolaCore" --scratch-path "$SCRATCH" resolve || rm -rf "$SCRATCH"

swift_build --product parola
swift_build --product parola-mcp
BIN="$(swift_build --show-bin-path)"

# Not Contents/MacOS: on a case-insensitive volume `parola` would overwrite the app's own `Parola` binary.
mkdir -p "$HELPERS"
cp -f "$BIN/parola" "$BIN/parola-mcp" "$HELPERS/"
# The debug map names every object file by its full path, home folder included.
strip -S "$HELPERS/parola" "$HELPERS/parola-mcp"

if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
  identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
  options=(--force --timestamp=none)
  [ "${ENABLE_HARDENED_RUNTIME:-NO}" = YES ] && options+=(--options runtime)
  codesign "${options[@]}" --entitlements "$ROOT/ParolaApp/parola.entitlements" --sign "$identity" "$HELPERS/parola"
  codesign "${options[@]}" --sign "$identity" "$HELPERS/parola-mcp"
fi

"$ROOT/scripts/check-helpers.sh" "$APP"
