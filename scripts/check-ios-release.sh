#!/bin/bash
# Fails if the iPhone and iPad app in an archive holds something Apple would refuse or that may not leave this Mac.
# Usage: scripts/check-ios-release.sh <Parola.xcarchive>
# The parts: the app, its widgets and its share extension, all with one version, a privacy manifest and debug symbols.
# Every file: no home folder path, no e-mail address of this Mac's owner.
set -uo pipefail

archive="${1:?usage: scripts/check-ios-release.sh <Parola.xcarchive>}"
app="$archive/Products/Applications/Parola.app"
here="$(dirname "$0")"
status=0
fail() { echo "✘ $1" >&2; status=1; }
value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2>/dev/null; }

[ -d "$app" ] || { echo "✘ $archive holds no Parola.app" >&2; exit 1; }

extensions="$(cd "$app/PlugIns" 2>/dev/null && find . -maxdepth 1 -name '*.appex' | sed 's|^\./||' | sort | paste -sd' ' -)"
[ "$extensions" = "ParolaShare.appex ParolaWidgets.appex" ] || fail "The extensions are \"$extensions\", not the share extension and the widgets"

version="$(value "$app" CFBundleShortVersionString) ($(value "$app" CFBundleVersion))"
for bundle in "$app" "$app"/PlugIns/*.appex; do
  name="$(basename "$bundle")"
  [ "$(value "$bundle" CFBundleShortVersionString) ($(value "$bundle" CFBundleVersion))" = "$version" ] || fail "$name: its version is not the app's, $version"
  plutil -lint -s "$bundle/PrivacyInfo.xcprivacy" >/dev/null 2>&1 || fail "$name: no privacy manifest"
  program="$bundle/$(value "$bundle" CFBundleExecutable)"
  [ "$(lipo -archs "$program" 2>/dev/null)" = arm64 ] || fail "$name: not built for arm64 alone"
  uuid="$(dwarfdump --uuid "$program" 2>/dev/null | awk '{print $2; exit}')"
  dwarfdump --uuid "$archive"/dSYMs/*.dSYM 2>/dev/null | grep -q "${uuid:-none}" || fail "$name: no debug symbols, so a crash report can't be read"
done

for framework in "$app"/Frameworks/*.framework; do
  [ -d "$framework" ] || continue
  [ -f "$framework/PrivacyInfo.xcprivacy" ] || fail "$(basename "$framework"): no privacy manifest"
done

[ -n "$(value "$app" CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName)" ] || fail "Parola.app: no icon"
for key in NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription; do
  [ -n "$(value "$app" $key)" ] || fail "Parola.app: no $key"
  for language in de es fr it; do
    plutil -extract $key raw "$app/$language.lproj/InfoPlist.strings" >/dev/null 2>&1 || fail "Parola.app: no $key in \"$language\""
  done
done

# An archive is signed for development, with the owner's address in it. The app and its extensions are signed again for the store, so their own
# signatures don't count; what other parts carry goes out as it is.
bare="$(mktemp -d)"
trap 'rm -rf "$bare"' EXIT
cp -Rc "$app" "$bare/"
for bundle in "$bare/Parola.app" "$bare"/Parola.app/PlugIns/*.appex; do rm -rf "$bundle/_CodeSignature" "$bundle/embedded.mobileprovision"; done
while IFS= read -r -d '' file; do
  [[ "$(file -b "$file")" == Mach-O* ]] && codesign --remove-signature "$file" 2>/dev/null
done < <(find "$bare" -type f -print0)
while IFS= read -r line; do fail "$line"; done < <("$here/find-private.sh" "$bare/Parola.app")

[ $status -eq 0 ] && echo "✓ Parola $version for iPhone and iPad: $(du -sh "$app" | cut -f1 | tr -d ' '), nothing missing, nothing private found"
exit $status
