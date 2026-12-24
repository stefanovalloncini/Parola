#!/usr/bin/env bash
# Fill the Homebrew cask template for a release and write dist/parola.rb.
# Usage: scripts/cask.sh VERSION [DMG]
# DMG defaults to dist/Parola-VERSION.dmg; if that file is missing the published one is downloaded.
# See RELEASING.md.

set -euo pipefail

cd "$(dirname "$0")/.."

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "Usage: scripts/cask.sh VERSION [DMG]"
  exit 1
fi

VERSION="$1"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "✘ VERSION must look like 1.2.3, got '$VERSION'."
  exit 1
fi

DMG="${2:-dist/Parola-$VERSION.dmg}"
TEMPLATE="packaging/homebrew/parola.rb.template"
OUT="dist/parola.rb"

if [ ! -f "$DMG" ]; then
  if [ "$#" -eq 2 ]; then
    echo "✘ $DMG does not exist."
    exit 1
  fi
  URL="https://github.com/stefanovalloncini/Parola/releases/download/v$VERSION/Parola-$VERSION.dmg"
  DOWNLOAD_DIR=$(mktemp -d)
  trap 'rm -rf "$DOWNLOAD_DIR"' EXIT
  DMG="$DOWNLOAD_DIR/Parola-$VERSION.dmg"
  echo "▶ $DMG is missing; downloading $URL"
  if ! curl -fL --progress-bar -o "$DMG" "$URL"; then
    echo "✘ Could not download the release DMG."
    exit 1
  fi
fi

if ! xcrun stapler validate "$DMG" >/dev/null 2>&1; then
  echo "✘ $DMG is not stapled. Notarize and staple it first (RELEASING.md), or run scripts/release.sh --ship."
  exit 1
fi

SHA=$(shasum -a 256 "$DMG" | awk '{print $1}')

mkdir -p dist
sed -e "s/@VERSION@/$VERSION/" -e "s/@SHA256@/$SHA/" "$TEMPLATE" > "$OUT"

if grep -q '@[A-Z0-9]*@' "$OUT"; then
  echo "✘ $OUT still has a placeholder."
  rm -f "$OUT"
  exit 1
fi

echo "✓ Wrote $OUT (version $VERSION, sha256 $SHA)"
echo "  Next: put it in the Homebrew tap (RELEASING.md, Homebrew cask)."
