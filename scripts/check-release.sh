#!/bin/bash
# Fails if something in a release may not leave this Mac or would be refused by Apple's notary service.
# Usage: scripts/check-release.sh <folder with Parola.app> [team ID]
# Every program: hardened runtime, secure timestamp, no get-task-allow, signed by the team (or by one certificate, without a team).
# The app: accepts only a signed update feed.
# Every file: no home folder path, no e-mail address of this Mac's owner, no mark of where it was downloaded.
set -uo pipefail

folder="${1:?usage: scripts/check-release.sh <folder with Parola.app> [team ID]}"
team="${2:-}"
app="$folder/Parola.app"
status=0
fail() { echo "✘ $1" >&2; status=1; }

authority() { codesign -dvv "$1" 2>&1 | sed -n 's/^Authority=//p' | head -1; }
signer="$(authority "$app")"
[ -n "$signer" ] || fail "Parola.app is not signed with a certificate"

# Without the second key Sparkle doesn't start, and nobody who has this version ever gets another.
for key in SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
  [ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$app/Contents/Info.plist" 2>/dev/null)" = true ] || fail "Parola.app: $key is not on"
done

programs=0
while IFS= read -r -d '' file; do
  kind="$(file -b "$file")"
  [[ "$kind" == Mach-O* ]] || continue
  programs=$((programs + 1))
  name="${file#"$folder"/}"
  signature="$(codesign -dvv "$file" 2>&1)"
  [ "$(authority "$file")" = "$signer" ] || fail "$name: not signed by $signer"
  if [ -n "$team" ]; then
    grep -q "^TeamIdentifier=$team$" <<<"$signature" || fail "$name: not signed by team $team"
  fi
  grep -q '^Timestamp=' <<<"$signature" || fail "$name: no secure timestamp"
  if [[ "$kind" == *executable* ]]; then
    grep -qE 'flags=.*[(,]runtime[,)]' <<<"$signature" || fail "$name: no hardened runtime"
    if codesign -d --entitlements - --xml "$file" 2>/dev/null | grep -q 'com.apple.security.get-task-allow'; then
      fail "$name: get-task-allow"
    fi
  fi
done < <(find "$folder" -type f -print0)
[ "$programs" -gt 0 ] || fail "no programs found in $folder"

# The owner's addresses are those of git and of the certificates in the keychain; Apple puts one in every Apple Development certificate.
private=("$HOME")
while IFS= read -r address; do private+=("$address"); done < <(
  { git config user.email; security find-identity -p codesigning; } | grep -oE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]+' \
    | grep -v '@users\.noreply\.github\.com$' | sort -u)
patterns=()
for text in "${private[@]}"; do patterns+=(-e "$text"); done
while IFS= read -r file; do
  fail "${file#"$folder"/}: holds $(LC_ALL=C grep -aoFh "${patterns[@]}" "$file" | sort | uniq -c | sort -rn | awk '{print $2" ("$1" times)"}' | paste -sd, -)"
done < <(LC_ALL=C grep -rlaF "${patterns[@]}" "$folder")

while IFS= read -r mark; do
  fail "$mark"
done < <(xattr -r "$folder" 2>/dev/null | grep -E 'com\.apple\.(quarantine|metadata:)')

[ $status -eq 0 ] && echo "✓ $programs programs signed by $signer; nothing private found"
exit $status
