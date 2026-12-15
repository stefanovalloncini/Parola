#!/bin/bash
# Run by Xcode for the app, after it embeds ParolaHelper.xpc: Xcode gives the helper its own copy of every package
# framework, but the helper loads the app's from Contents/Frameworks, so the copy goes and the helper is signed again.
set -euo pipefail

HELPER="$TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/XPCServices/ParolaHelper.xpc"
[ -d "$HELPER/Contents/Frameworks" ] || exit 0
rm -rf "$HELPER/Contents/Frameworks"

if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
  codesign --force --timestamp=none --preserve-metadata=identifier,entitlements,flags \
    --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$HELPER"
fi
