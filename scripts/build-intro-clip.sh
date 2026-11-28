#!/bin/bash
# Builds one demo clip for the first-run introduction. Run from anywhere:
#
#   scripts/build-intro-clip.sh <en|it> [recording] [--text "what the clip says"] [--voice NAME] [--takes N]
#
# Without a recording, Parola's own Pocket voice for the language (Alba in English, Giovanni in Italian) reads the
# introduction's sentence N times (4 by default). Whisper listens to each take, and the script ships the one that passes
# its checks and runs closest to the median length. If none passes it prints why and changes nothing.
#
# Dev-only, never run in a gate. It downloads the voice pack (about 300 MB) into a temporary store and deletes the store at
# the end, so it needs the network. PAROLA_INTRO_CLIP_VOICES_ROOT=<dir> reuses (and keeps) a store instead; the folder has
# to sit under $TMPDIR. Run it as `taskpolicy -b scripts/build-intro-clip.sh ...` to keep the render and Whisper in the background.
#
# To ship a real voice, hand it the take:
#
#   scripts/build-intro-clip.sh en ~/Desktop/intro-en.wav
#   scripts/build-intro-clip.sh it ~/Desktop/intro-it.wav --text "Questa è Parola. Ascolta una parola alla volta."
#
# Any format afconvert reads works (wav, aiff, m4a, mp3). Record about twelve seconds in a quiet room, one take, no
# music, and read the introduction's sentence: the transcript the introduction types out is whatever the CLI hears, so a
# clean take is the whole trick. With --text each word the model heard takes the casing and punctuation of the reference
# word it matches, and the count of matches is printed — write the reference the way it should read on screen, since that
# is what ships. Without --text the only edit is the app's name, written "Parola" wherever it is heard.
#
# The clip and its transcript land in ParolaApp/ParolaApp/Resources/Introduction/ and are committed. Re-running overwrites them.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

if [ ! -x ParolaCore/.build/debug/parola ]; then
    taskpolicy -b swift build --package-path ParolaCore
fi

exec scripts/build-intro-clip.swift "$@"
