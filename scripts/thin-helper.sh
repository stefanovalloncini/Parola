#!/bin/bash
# Run by Xcode for the app, after it embeds ParolaHelper.xpc: Xcode gives the helper its own copy of every package
# framework, but the helper loads the app's from Contents/Frameworks, so the copy goes and the helper is signed again.
set -euo pipefail

HELPER="$TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/XPCServices/ParolaHelper.xpc"
if [ ! -d "$HELPER" ]; then
  echo "error: thin-helper.sh: the app has no helper at $HELPER" >&2
  exit 1
fi

if [ -d "$HELPER/Contents/Frameworks" ]; then
  rm -rf "$HELPER/Contents/Frameworks"
  if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
    codesign --force --timestamp=none --preserve-metadata=identifier,entitlements,flags \
      --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$HELPER"
  fi
fi

if [ -e "$HELPER/Contents/Frameworks" ]; then
  echo "error: thin-helper.sh: the helper still carries its own frameworks" >&2
  exit 1
fi
