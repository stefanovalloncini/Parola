#!/usr/bin/env bash
# Signs a Sparkle update with the developer's EdDSA private key. In the update feed, an .xml file, the signature goes into the file.
# The tool comes with the Sparkle package Xcode downloads; SPARKLE_BIN names another copy of its bin folder.
# --check-key only checks that the private key in the keychain belongs to SUPublicEDKey in project.yml.
# --verify <feed> checks that nobody changed the feed since it was signed.

set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <path-to-dmg-or-zip-or-feed> | --check-key | --verify <feed>"
  exit 1
fi

ASSET="$1"

# Sparkle's checkout also has a sign_update for its retired DSA keys, so the path is spelled out.
SIGN_UPDATE="${SPARKLE_BIN:+$SPARKLE_BIN/sign_update}"
if [ -z "$SIGN_UPDATE" ]; then
  SIGN_UPDATE=$(ls -t ~/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update 2>/dev/null | head -1 || true)
fi

if [ ! -x "$SIGN_UPDATE" ]; then
  cat <<EOF
✘ Couldn't find Sparkle's sign_update binary.
  It comes with the Sparkle package. After your first xcodebuild, look under
  ~/Library/Developer/Xcode/DerivedData/.../SourcePackages/artifacts/sparkle/Sparkle/bin
  and pass that folder as SPARKLE_BIN.
EOF
  exit 1
fi

REPO="$(cd "$(dirname "$0")/.." && pwd)"
EXPECTED_PUBKEY=$(grep -E '^[[:space:]]+SUPublicEDKey:' "$REPO/ParolaApp/project.yml" | head -1 | sed -E 's/.*"([^"]*)".*/\1/')

if [ -z "$EXPECTED_PUBKEY" ]; then
  cat <<EOF
⚠ SUPublicEDKey is empty in ParolaApp/project.yml.
  This build's Sparkle integration will not verify any signature, so signing
  this asset would only be useful for a future release that pins a real key.
  Aborting to avoid shipping a mismatched signature.
EOF
  exit 1
fi

KEYCHAIN_PUBKEY=$("$(dirname "$SIGN_UPDATE")/generate_keys" -p) || KEYCHAIN_PUBKEY=""
if [ "$KEYCHAIN_PUBKEY" != "$EXPECTED_PUBKEY" ]; then
  cat <<EOF
✘ The Sparkle key in this Mac's keychain is not the one Parola is built with.
    keychain:     ${KEYCHAIN_PUBKEY:-none}
    project.yml:  $EXPECTED_PUBKEY
  Installed copies would refuse an update signed with it. Import the right private key
  with generate_keys -f <file> (RELEASING.md, One-time setup).
EOF
  exit 1
fi

if [ "$ASSET" = --check-key ]; then
  echo "✓ The Sparkle key in the keychain matches SUPublicEDKey."
  exit 0
fi

if [ "$ASSET" = --verify ]; then
  "$SIGN_UPDATE" --verify "${2:?usage: $0 --verify <feed>}"
  echo "✓ $2 is as it was signed."
  exit 0
fi

echo "▶ Signing $ASSET with $SIGN_UPDATE"
"$SIGN_UPDATE" "$ASSET"
if [[ "$ASSET" == *.xml ]]; then "$SIGN_UPDATE" --verify "$ASSET"; fi
