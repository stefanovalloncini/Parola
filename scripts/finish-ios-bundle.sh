#!/bin/bash
# The last build step of the iPhone app and of its widgets. It leaves out the voice data FluidAudio brings along, which
# neither uses and which is under GPL-3.0 and CC BY-SA, and stops the build when anything else unexpected is in there.
set -euo pipefail

bundle="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
rm -rf "$bundle/FluidAudio_LuxTtsG2pResources.bundle"

# The extensions inside the app run this step themselves.
unexpected="$(cd "$bundle" && find . -path ./PlugIns -prune -o \
  \( -name '*.bundle' ! -name 'ParolaCore_ParolaCore.bundle' -o -iname '*luxtts*' \) -print -prune | tr '\n' ' ')"
if [ -n "$unexpected" ]; then
  echo "error: ${bundle##*/} holds files nobody has checked: ${unexpected% }. If they are FluidAudio's voice data under a new name, remove them in scripts/finish-ios-bundle.sh. If the app needs them, allow them there and add their licence to ParolaiOS/ParolaiOS/Resources/Acknowledgements.txt."
  exit 1
fi
