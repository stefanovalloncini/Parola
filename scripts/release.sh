#!/usr/bin/env bash
# Build a release .dmg of Parola, signed with the Developer ID certificate.
# Default: archive, sign, check, package the DMG. The remaining steps print at the end.
# With --ship: also notarize, staple, sign the Sparkle update, and add the item to appcast.xml.
# With --resume: goes on with a --ship that stopped after the DMG was built.
# With --preview: the same, signed with a certificate of our own. Nothing is notarized, and macOS asks people to allow it.
# See RELEASING.md for the full release ritual.

set -euo pipefail

cd "$(dirname "$0")/.."

SHIP=0
RESUME=0
PREVIEW=0
VERSION=""
IDENTITY=""
NOTARY_PROFILE="parola-notarize"
for arg in "$@"; do
  case "$arg" in
    --ship) SHIP=1 ;;
    --resume) SHIP=1; RESUME=1 ;;
    --preview) PREVIEW=1 ;;
    --identity=*) IDENTITY="${arg#--identity=}" ;;
    --notary-profile=*) NOTARY_PROFILE="${arg#--notary-profile=}" ;;
    -h|--help)
      cat <<EOF
Usage: scripts/release.sh [VERSION] [--preview] [--ship | --resume] [--identity=<name or SHA-1>]
                          [--notary-profile=<keychain-profile>]

Without --ship the script stops after building a signed DMG and prints the
remaining manual steps. With --ship the script runs the full pipeline:

  archive → sign → check → DMG → notarize (--wait) → staple →
  sign-update → append the release to appcast.xml.

--resume goes on with a --ship that stopped after its DMG was built, because Apple took
too long or the network went away. It builds nothing and sends nothing twice.

It signs with the Developer ID Application certificate in the keychain.
--preview signs with a certificate of our own instead, "Parola Preview" unless
--identity names another, skips notarizing and puts a "How to Open" text in the DMG.

VERSION is MARKETING_VERSION in ParolaApp/project.yml. Naming another one fails.
--notary-profile defaults to "parola-notarize". Set it up with
'xcrun notarytool store-credentials parola-notarize ...' — see RELEASING.md.
EOF
      exit 0
      ;;
    -*) echo "✘ Unknown flag: $arg"; exit 2 ;;
    *) VERSION="$arg" ;;
  esac
done

SOURCE_VERSION=$(grep -E 'MARKETING_VERSION:' ParolaApp/project.yml | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
VERSION="${VERSION:-$SOURCE_VERSION}"
if [ "$VERSION" != "$SOURCE_VERSION" ]; then
  echo "✘ The source says $SOURCE_VERSION, not $VERSION. Run scripts/bump.sh $VERSION first."
  exit 1
fi

for tool in xcodegen create-dmg; do
  if ! command -v $tool >/dev/null 2>&1; then
    echo "✘ $tool not found. Install with: brew install $tool"; exit 1
  fi
done

if [ "$PREVIEW" -eq 1 ]; then
  WANTED="${IDENTITY:-Parola Preview}"
  FOUND=$(security find-identity -p codesigning)
else
  WANTED="${IDENTITY:-Developer ID Application: }"
  FOUND=$(security find-identity -v -p codesigning)
fi
# One "SHA-1 name" line for each certificate; security lists a trusted one twice.
FOUND=$(sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "([^"]+)".*/\1 \2/p' <<<"$FOUND" | sort -u | grep -F "$WANTED" || true)
if [ "$(grep -c . <<<"$FOUND")" -ne 1 ]; then
  echo "✘ Expected one certificate for \"$WANTED\" in the keychain. Found:"
  echo "${FOUND:-  none}"
  echo "  Pick one of several with --identity=<SHA-1>. To make one, see RELEASING.md."
  exit 1
fi
IDENTITY="${FOUND%% *}"
IDENTITY_NAME="${FOUND#* }"
if [[ "$IDENTITY_NAME" == "Apple Development: "* || "$IDENTITY_NAME" == *@* ]]; then
  echo "✘ \"$IDENTITY_NAME\" can't sign a copy for other people."
  echo "  An Apple Development certificate is for trying an app on your own devices, and it puts"
  echo "  your e-mail address in every copy. See RELEASING.md for the certificates that can."
  exit 1
fi

TEAM_ID=""
if [ "$PREVIEW" -eq 0 ]; then
  TEAM_ID=$(sed -nE 's/^Developer ID Application: .*\(([A-Z0-9]{10})\)$/\1/p' <<<"$IDENTITY_NAME")
  if [ -z "$TEAM_ID" ]; then
    echo "✘ \"$IDENTITY_NAME\" is not a Developer ID Application certificate. Apple notarizes no other."
    exit 1
  fi
fi

DIST="dist"
ARCHIVE="$DIST/Parola-$VERSION.xcarchive"
CONTENTS="$DIST/Parola-$VERSION"
APP_PATH="$CONTENTS/Parola.app"
DMG="$DIST/Parola-$VERSION.dmg"
SPARKLE_TOOLS="$DIST/sparkle-bin"
# What --resume needs to know: the commit and certificate the DMG was made with, then Apple's number for it.
PROGRESS="$DIST/ship-$VERSION.txt"

if [ "$SHIP" -eq 1 ]; then
  # Builds rewrite Package.resolved, so its changes don't count.
  if [ "$(git describe --tags --exact-match --match "v$VERSION" 2>/dev/null)" != "v$VERSION" ] \
    || ! git diff --quiet HEAD -- . ':(exclude)ParolaCore/Package.resolved'; then
    echo "✘ --ship builds the tagged commit only: check out v$VERSION with no local changes."
    exit 1
  fi
  if grep -qF "<title>Version $VERSION</title>" appcast.xml 2>/dev/null; then
    echo "✘ appcast.xml already has an item for $VERSION. Remove it before re-releasing."
    exit 1
  fi
  if [ "$RESUME" -eq 1 ] && { [ ! -f "$DMG" ] || [ ! -d "$APP_PATH" ] \
    || [ "$(sed -n 1p "$PROGRESS" 2>/dev/null)" != "$(git rev-parse HEAD) $IDENTITY" ]; }; then
    echo "✘ $DIST has no finished DMG of this commit and certificate to go on with. Run --ship."
    exit 1
  fi
  if [ "$PREVIEW" -eq 0 ]; then
    echo "▶ Checking that Apple's notary service lets this Mac in…"
    if ! ANSWER=$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --output-format json 2>&1); then
      tail -5 <<<"$ANSWER"
      echo "✘ It doesn't, with the profile \"$NOTARY_PROFILE\". Without a network, try again later. For a wrong"
      echo "  password, store it again (RELEASING.md, One-time setup). For an agreement, accept it on"
      echo "  developer.apple.com/account."
      exit 1
    fi
  fi
fi

echo "▶ Parola $VERSION, signed by \"$IDENTITY_NAME\""
if [ "$PREVIEW" -eq 1 ]; then
  echo "  A preview: Apple does not check it, and macOS stops people from opening it until they allow it."
fi

build_dmg() {
  mkdir -p "$DIST"
  rm -rf "$ARCHIVE" "$CONTENTS" "$DMG" "$PROGRESS" "$SPARKLE_TOOLS"
  mkdir "$CONTENTS"

  # Some packages keep the path of their source in the app, so the build runs outside the home folder.
  BUILD_FOLDER=$(mktemp -d /private/tmp/parola-release.XXXXXX)
  trap 'rm -rf "$BUILD_FOLDER"' EXIT

  # Both questions macOS may ask come now, while somebody is here, and not after the build.
  echo "▶ Trying the certificate and the Finder (if macOS asks, allow both)…"
  cp /usr/bin/true "$DIST/try-signing"
  if ! codesign --force --timestamp --sign "$IDENTITY" "$DIST/try-signing"; then
    echo "✘ This certificate can't sign now. Without a network, Apple's time stamp is missing too: try again."
    exit 1
  fi
  if ! osascript -e 'tell application "Finder" to get name of startup disk' >/dev/null; then
    echo "✘ The Finder lays out the disk image, and this terminal may not control it. Allow it in"
    echo "  System Settings › Privacy & Security › Automation."
    exit 1
  fi

  echo "▶ Regenerating Xcode project…"
  (cd ParolaApp && xcodegen generate >/dev/null)

  echo "▶ Archiving (log in $DIST/archive.log)…"
  # Signed to run locally: sign-app.sh signs every part afterwards, the same way for both kinds of certificate.
  xcodebuild \
    -project ParolaApp/ParolaApp.xcodeproj \
    -scheme ParolaApp \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$BUILD_FOLDER" \
    -archivePath "$ARCHIVE" \
    ARCHS=arm64 \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY=- \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    archive > "$DIST/archive.log" 2>&1 || {
      grep -E "(^|: )(fatal )?error: |✘" "$DIST/archive.log" | sort -u | head -20
      echo "✘ Archive failed. The whole log is in $DIST/archive.log."
      exit 1
    }

  ditto "$ARCHIVE/Products/Applications/Parola.app" "$APP_PATH"
  echo "▶ Built $APP_PATH"

  HELPER_PROCESS="$APP_PATH/Contents/XPCServices/ParolaHelper.xpc"
  if [ ! -d "$HELPER_PROCESS" ] || [ -e "$HELPER_PROCESS/Contents/Frameworks" ]; then
    echo "✘ The app's ParolaHelper.xpc is missing or carries its own frameworks. The app's build phase"
    echo "  (scripts/thin-helper.sh) drops them; its output is in $DIST/archive.log."
    exit 1
  fi

  echo "▶ Signing every part of the app…"
  scripts/sign-app.sh "$APP_PATH" "$IDENTITY" "$TEAM_ID"

  echo "▶ Checking the bundled command-line tools…"
  if ! scripts/check-helpers.sh "$APP_PATH"; then
    echo "✘ The app's Contents/Helpers lacks a working parola or parola-mcp. The Release build phase"
    echo "  (scripts/build-helpers.sh) builds them; its output is in $DIST/archive.log."
    exit 1
  fi

  HOW_TO_OPEN=()
  if [ "$PREVIEW" -eq 1 ]; then
    cp packaging/how-to-open.txt "$CONTENTS/How to Open.txt"
    HOW_TO_OPEN=(--icon "How to Open.txt" 270 300)
  fi

  echo "▶ Checking the signatures, and that nothing private is inside…"
  scripts/check-release.sh "$CONTENTS" "$TEAM_ID"

  echo "▶ Making the DMG. Leave its window alone: what is moved in there is moved in the DMG too…"
  create-dmg --volname "Parola $VERSION" --window-size 540 400 --icon-size 96 \
    --icon "Parola.app" 160 170 --hide-extension "Parola.app" --app-drop-link 380 170 \
    ${HOW_TO_OPEN[@]+"${HOW_TO_OPEN[@]}"} "$DMG" "$CONTENTS"
  if [ "$PREVIEW" -eq 0 ]; then
    codesign --force --timestamp --identifier app.parola.ParolaApp.dmg --sign "$IDENTITY" "$DMG"
  fi
  echo "▶ Opening the DMG to see that the app is in it…"
  scripts/check-dmg.sh "$DMG"
  ditto "$BUILD_FOLDER/SourcePackages/artifacts/sparkle/Sparkle/bin" "$SPARKLE_TOOLS"
}

if [ "$RESUME" -eq 1 ]; then
  echo "▶ Going on with $DMG"
else
  build_dmg
  if [ "$SHIP" -eq 1 ]; then echo "$(git rev-parse HEAD) $IDENTITY" > "$PROGRESS"; fi
fi

if [ "$SHIP" -eq 0 ]; then
  echo
  echo "✓ Built $DMG (signed and checked, not notarized)"
  echo
  echo "Install it and go through the list in RELEASING.md. Then, on the tagged commit:"
  if [ "$PREVIEW" -eq 1 ]; then
    echo "  ./scripts/release.sh --preview --ship   # signs the update for Sparkle, writes appcast.xml"
  else
    echo "  ./scripts/release.sh --ship             # notarizes, signs the update for Sparkle, writes appcast.xml"
  fi
  exit 0
fi

echo
echo "▶ Checking the Sparkle key…"
export SPARKLE_BIN="$SPARKLE_TOOLS"
./scripts/sign-update.sh --check-key
if [ -f appcast.xml ] && ! ./scripts/sign-update.sh --verify appcast.xml; then
  echo "✘ appcast.xml changed since the last release signed it, and this one would sign the change too."
  echo "  Compare it with the one on the last release. If the change is yours, sign it first:"
  echo "  ./scripts/sign-update.sh appcast.xml"
  exit 1
fi

notary() {
  local command="$1"
  shift
  xcrun notarytool "$command" "$@" --keychain-profile "$NOTARY_PROFILE"
}

if [ "$PREVIEW" -eq 0 ]; then
  SUBMISSION=$(sed -n 2p "$PROGRESS")
  if [ -z "$SUBMISSION" ]; then
    echo "▶ Sending $DMG to Apple…"
    SUBMISSION=$(notary submit "$DMG" --output-format json | plutil -extract id raw -o - - 2>/dev/null) || {
      echo "✘ It didn't get there. The DMG is ready: go on with ./scripts/release.sh --resume"
      exit 1
    }
    echo "$SUBMISSION" >> "$PROGRESS"
  fi

  echo "▶ Waiting for Apple's check of $SUBMISSION (minutes as a rule; Control-C is safe, --resume goes on)…"
  notary wait "$SUBMISSION" --timeout 1h || true
  # wait and submit end well whatever Apple decided, so the decision is asked for.
  STATUS=$(notary info "$SUBMISSION" --output-format json | plutil -extract status raw -o - - 2>/dev/null) || STATUS=""
  case "$STATUS" in
    Accepted) ;;
    ""|"In Progress")
      echo "✘ Apple hasn't answered yet, or can't be reached. Nothing is lost: go on later with ./scripts/release.sh --resume"
      exit 1
      ;;
    *)
      notary log "$SUBMISSION" || true
      echo "✘ Apple said $STATUS; the log above names each file and why. Nothing was published."
      echo "  After a fix, scripts/bump.sh makes the next version: a tag that is on GitHub stays as it is."
      exit 1
      ;;
  esac

  echo "▶ Stapling notarization ticket…"
  # The ticket can take a moment to appear after the answer.
  if ! xcrun stapler staple "$DMG" && ! { sleep 60; xcrun stapler staple "$DMG"; }; then
    echo "✘ stapler failed. Apple accepted the DMG: go on in a few minutes with ./scripts/release.sh --resume"
    exit 1
  fi

  if ! spctl --assess --type execute --verbose "$APP_PATH" 2>&1; then
    echo "✘ Gatekeeper still rejects the app after notarizing. Aborting."
    exit 1
  fi
fi

echo "▶ Signing Sparkle update…"
SIGN_OUTPUT=$(./scripts/sign-update.sh "$DMG" 2>&1) || { echo "$SIGN_OUTPUT"; exit 1; }
echo "$SIGN_OUTPUT"
ED_SIG=$(echo "$SIGN_OUTPUT" | grep -oE 'sparkle:edSignature="[^"]+"' | head -1 || true)
LENGTH=$(echo "$SIGN_OUTPUT" | grep -oE 'length="[^"]+"' | head -1 || true)
if [ -z "$ED_SIG" ]; then
  echo "✘ Could not extract sparkle:edSignature from sign-update output. Re-run scripts/sign-update.sh manually."
  exit 1
fi

PUB_DATE=$(LC_ALL=C date -u +"%a, %d %b %Y %H:%M:%S %z")
DMG_NAME=$(basename "$DMG")

# sparkle:version is compared against the installed app's CFBundleVersion, so it must be
# the build number, not the marketing version, or Sparkle never sees the update as newer.
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")
if [ -z "$BUILD" ]; then
  echo "✘ Could not read CFBundleVersion from $APP_PATH/Contents/Info.plist."
  exit 1
fi
MIN_OS=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$APP_PATH/Contents/Info.plist")

# The version's section of the changelog, and its opening lines for the updater's window.
NOTES="$DIST/notes-$VERSION.md"
awk -v version="$VERSION" '/^## /{ours=($2==version);next} ours' CHANGELOG.md > "$NOTES"
SUMMARY=$(sed '/^### /,$d' "$NOTES" | sed '/./,$!d')
[ -n "$SUMMARY" ] || SUMMARY=$(sed '/./,$!d' "$NOTES")

ITEM=$(cat <<APPCAST
        <item>
            <title>Version $VERSION</title>
            <pubDate>$PUB_DATE</pubDate>
            <sparkle:version>$BUILD</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
            <description sparkle:format="markdown"><![CDATA[
$SUMMARY
]]></description>
            <enclosure
                url="https://github.com/stefanovalloncini/Parola/releases/download/v$VERSION/$DMG_NAME"
                $ED_SIG
                $LENGTH
                type="application/octet-stream" />
        </item>
APPCAST
)

# Written and signed in dist/, so a stop here leaves the feed as it was.
APPCAST_FILE="$DIST/appcast.xml"
rm -f "$APPCAST_FILE"
[ ! -f appcast.xml ] || cp appcast.xml "$APPCAST_FILE"
ITEM_MARKER="<!-- New items go directly below this line, newest first. -->"

if [ ! -f "$APPCAST_FILE" ]; then
  cat > "$APPCAST_FILE" <<SKELETON
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Parola</title>
        <link>https://github.com/stefanovalloncini/Parola/releases/latest/download/appcast.xml</link>
        <description>Updates for Parola.</description>
        <language>en</language>
        $ITEM_MARKER
    </channel>
</rss>
SKELETON
  echo "▶ Created $APPCAST_FILE"
fi

if ! grep -qF "$ITEM_MARKER" "$APPCAST_FILE"; then
  echo "✘ $APPCAST_FILE is missing the insertion marker:"
  echo "    $ITEM_MARKER"
  echo "  Add it back inside <channel>, or append this item by hand:"
  echo "$ITEM"
  exit 1
fi

ITEM_FILE=$(mktemp)
printf '%s\n' "$ITEM" > "$ITEM_FILE"
sed "/New items go directly below/r $ITEM_FILE" "$APPCAST_FILE" > "$APPCAST_FILE.tmp"
mv "$APPCAST_FILE.tmp" "$APPCAST_FILE"
rm -f "$ITEM_FILE"

if ! grep -qF "<title>Version $VERSION</title>" "$APPCAST_FILE"; then
  echo "✘ Failed to insert the $VERSION item into $APPCAST_FILE. Add it by hand:"
  echo "$ITEM"
  exit 1
fi

# Installed copies refuse a feed without this signature, or one changed after it.
./scripts/sign-update.sh "$APPCAST_FILE"
mv "$APPCAST_FILE" appcast.xml
APPCAST_FILE="appcast.xml"

echo
if [ "$PREVIEW" -eq 1 ]; then
  { cat packaging/how-to-open.txt; echo; cat "$NOTES"; } > "$NOTES.tmp" && mv "$NOTES.tmp" "$NOTES"
  echo "✓ $DMG is signed for Sparkle (build $BUILD). It is NOT notarized: macOS will ask people to allow it."
else
  echo "✓ $DMG is notarized and signed for Sparkle (build $BUILD)."
fi
echo "✓ Added the $VERSION item to $APPCAST_FILE and signed it. Nothing is published yet."
echo "  Any later change to $APPCAST_FILE needs ./scripts/sign-update.sh $APPCAST_FILE again."
echo
echo "Next:"
echo "  git add $APPCAST_FILE && git commit -m \"appcast: $VERSION\" && git push"
echo "  gh release create v$VERSION \"$DMG\" $APPCAST_FILE --verify-tag --title \"$VERSION\" --notes-file $NOTES"
echo "  Don't mark it as a pre-release: installed copies read appcast.xml from the latest full release."
if [ "$PREVIEW" -eq 0 ]; then
  echo "  ./scripts/cask.sh $VERSION \"$DMG\"   # Homebrew cask, after the release is published"
fi
