#!/bin/bash
# Dev-only, never run in a gate. Downloads Supertonic into a temporary store, renders every bundled
# preview clip with the app's renderer, and deletes the store. Needs the network and about 175 MB.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/ParolaCore/Sources/ParolaSpeech/Resources/Previews"

PAROLA_BUILD_VOICE_PREVIEWS=1 PAROLA_VOICE_PREVIEWS_OUT="$out" \
    taskpolicy -b swift test --package-path "$root/ParolaCore" --filter VoicePreviewBuilder

cat "${TMPDIR:-/tmp}/voice-previews-report.txt"
du -ch "$out"/*.m4a | tail -1
