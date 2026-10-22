#!/bin/bash
# Dev-only, never run in a gate. Downloads the readable voice packs into a temporary store, renders every
# bundled preview clip with the app's renderers, and deletes the store. Needs the network and about 1.7 GB.
# PAROLA_VOICE_PREVIEWS_PACKS=a,b limits the packs; PAROLA_VOICE_PREVIEWS_ROOT=<dir> reuses (and keeps) a store, which has to sit under $TMPDIR.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/ParolaCore/Sources/ParolaSpeech/Resources/Previews"

PAROLA_BUILD_VOICE_PREVIEWS=1 PAROLA_VOICE_PREVIEWS_OUT="$out" \
    taskpolicy -b swift test --package-path "$root/ParolaCore" --filter VoicePreviewBuilder

cat "${TMPDIR:-/tmp}/voice-previews-report.txt"
du -ch "$out"/*.m4a | tail -1
