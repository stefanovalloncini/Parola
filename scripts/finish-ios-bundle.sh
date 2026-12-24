#!/bin/bash
# The last build step of the iPhone app and of its widgets. It leaves out the voice data FluidAudio brings along, which
# neither uses and which is under GPL-3.0 and CC BY-SA, and stops the build when anything else unexpected is in there,
# or the keyboard when PAROLA_KEYBOARD is NO.
set -euo pipefail

bundle="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
rm -rf "$bundle/FluidAudio_LuxTtsG2pResources.bundle"
# Signed for development, with the developer's e-mail address in it, and not signed again for the store; the app's own signature covers it.
rm -rf "$bundle"/*.bundle/_CodeSignature

# The extensions inside the app run this step themselves.
unexpected="$(cd "$bundle" && find . -path ./PlugIns -prune -o \
  \( -name '*.bundle' ! -name 'ParolaCore_ParolaCore.bundle' -o -iname '*luxtts*' \) -print -prune | tr '\n' ' ')"
if [ -n "$unexpected" ]; then
  echo "error: ${bundle##*/} holds files nobody has checked: ${unexpected% }. If they are FluidAudio's voice data under a new name, remove them in scripts/finish-ios-bundle.sh. If the app needs them, allow them there and add their licence to ParolaiOS/ParolaiOS/Resources/Acknowledgements.txt."
  exit 1
fi

case "${PAROLA_KEYBOARD:-}" in
  YES) ;;
  NO)
    if [ -e "$bundle/PlugIns/ParolaKeyboard.appex" ]; then
      echo "error: PAROLA_KEYBOARD is NO, but ${bundle##*/} still holds the keyboard. Clean the build folder and build again."
      exit 1
    fi
    ;;
  *)
    echo "error: PAROLA_KEYBOARD has to be YES or NO, not '${PAROLA_KEYBOARD:-}'."
    exit 1
    ;;
esac
