#!/bin/bash
# Build the iPhone and iPad app for the App Store and TestFlight.
set -euo pipefail

cd "$(dirname "$0")/.."

TEAM=""
UPLOAD=0
for arg in "$@"; do
  case "$arg" in
    --team=*) TEAM="${arg#--team=}" ;;
    --upload) UPLOAD=1 ;;
    *)
      cat <<'USAGE'
Usage: scripts/release-ios.sh [--team=TEAMID] [--upload]

Without arguments it builds the app unsigned and checks it. Nothing goes to Apple.
--team signs it for the App Store with that team. Xcode has to know the account (Settings › Accounts).
--upload also sends it to App Store Connect, where it appears under TestFlight. It publishes nothing.
USAGE
      [ "$arg" = --help ] && exit 0 || exit 1
      ;;
  esac
done
if [ "$UPLOAD" -eq 1 ] && [ -z "$TEAM" ]; then
  echo "✘ --upload needs --team=TEAMID."
  exit 1
fi
if [ -n "$TEAM" ] && ! [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "✘ A team ID has ten letters and digits, got \"$TEAM\"."
  exit 1
fi
# Builds rewrite Package.resolved, so its changes don't count.
if [ "$UPLOAD" -eq 1 ] && ! git diff --quiet HEAD -- . ':(exclude)ParolaCore/Package.resolved'; then
  echo "✘ --upload sends a committed state only, and there are local changes."
  exit 1
fi

VERSION=$(grep -E 'MARKETING_VERSION:' ParolaiOS/project.yml | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
# App Store Connect takes each build number once per version; the commit count rises with every commit.
BUILD=$(git rev-list --count HEAD)
DIST="dist/ios"
ARCHIVE="$DIST/Parola-$VERSION-$BUILD.xcarchive"
mkdir -p "$DIST"
rm -rf "$ARCHIVE"
# Some packages keep the path of their source in the app, so the build runs outside the home folder.
BUILD_FOLDER=$(mktemp -d /private/tmp/parola-ios-release.XXXXXX)
trap 'rm -rf "$BUILD_FOLDER"' EXIT

if [ -n "$TEAM" ]; then
  SIGNING=(-allowProvisioningUpdates "DEVELOPMENT_TEAM=$TEAM" "CODE_SIGN_IDENTITY=Apple Development")
  echo "▶ Parola $VERSION ($BUILD) for iPhone and iPad, team $TEAM"
else
  SIGNING=(CODE_SIGNING_ALLOWED=NO)
  echo "▶ Parola $VERSION ($BUILD) for iPhone and iPad, unsigned: a rehearsal"
fi

(cd ParolaiOS && xcodegen generate -q)
xcodebuild archive \
  -project ParolaiOS/ParolaiOS.xcodeproj \
  -scheme ParolaiOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD_FOLDER" \
  -archivePath "$ARCHIVE" \
  "CURRENT_PROJECT_VERSION=$BUILD" \
  "${SIGNING[@]}" > "$DIST/archive.log" 2>&1 || {
    grep -E "(^|: )(fatal )?error: |✘" "$DIST/archive.log" | sort -u | head -20
    echo "✘ The build failed. The whole log is in $DIST/archive.log."
    exit 1
  }

scripts/check-ios-release.sh "$ARCHIVE"
if [ -z "$TEAM" ]; then
  echo "  Unsigned, in $ARCHIVE. With --team=TEAMID it is signed for the App Store."
  exit 0
fi

# export_archive <export|upload>: signs the archive for the store and keeps it here, or sends it to Apple.
export_archive() {
  local options="$DIST/export-options.plist"
  cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>$1</string>
	<key>teamID</key>
	<string>$TEAM</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
PLIST
  xcodebuild -exportArchive -allowProvisioningUpdates -archivePath "$ARCHIVE" -exportOptionsPlist "$options" \
    -exportPath "$DIST/Parola-$VERSION-$BUILD" > "$DIST/$1.log" 2>&1 || {
      grep -E "(^|: )error: |✘" "$DIST/$1.log" | sort -u | head -20
      echo "✘ Apple or Xcode refused it. The whole log is in $DIST/$1.log."
      exit 1
    }
}

export_archive export
# The app itself, as people get it. The symbols beside it stay with Apple, which reads crash reports with them.
ditto -x -k "$DIST/Parola-$VERSION-$BUILD/Parola.ipa" "$BUILD_FOLDER/package"
codesign --verify --deep --strict "$BUILD_FOLDER/package/Payload/Parola.app"
if ! scripts/find-private.sh "$BUILD_FOLDER/package/Payload"; then
  echo "✘ That may not leave this Mac. Nothing was sent."
  exit 1
fi

if [ "$UPLOAD" -eq 1 ]; then
  export_archive upload
  echo "✓ Sent. It appears in App Store Connect under TestFlight once Apple has processed it. Nothing is published."
else
  echo "✓ Signed, in $DIST/Parola-$VERSION-$BUILD. --upload sends it to App Store Connect."
fi
