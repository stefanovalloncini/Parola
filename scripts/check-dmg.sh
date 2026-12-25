#!/usr/bin/env bash
# Checks that a release DMG holds a whole Parola.app and the Applications shortcut, and nothing in its Trash.
# Usage: scripts/check-dmg.sh DMG

set -euo pipefail

DMG="$1"
MOUNT=$(mktemp -d /private/tmp/parola-dmg.XXXXXX)
trap 'hdiutil detach "$MOUNT" >/dev/null 2>&1 || true; rmdir "$MOUNT" 2>/dev/null || true' EXIT
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DMG" >/dev/null 2>&1 || { echo "✘ $DMG doesn't open."; exit 1; }

if [ ! -x "$MOUNT/Parola.app/Contents/MacOS/Parola" ] || [ ! -L "$MOUNT/Applications" ] || [ -e "$MOUNT/.Trashes" ]; then
  echo "✘ $DMG lacks Parola.app or the Applications shortcut, or has something in its Trash. Make it again."
  exit 1
fi
if ! codesign --verify --deep --strict "$MOUNT/Parola.app"; then
  echo "✘ The signature of the app in $DMG is broken."
  exit 1
fi
echo "✓ $DMG holds Parola.app, whole and signed"
