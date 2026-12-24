#!/bin/bash
# Names every file under a folder that holds the home folder's path or an e-mail address of this Mac's owner; exits 1 if there is one.
# Usage: scripts/find-private.sh <folder>
# The addresses are those of git and of the certificates in the keychain; Apple puts one in every Apple Development certificate.
set -uo pipefail

folder="${1:?usage: scripts/find-private.sh <folder>}"
patterns=(-e "$HOME")
while IFS= read -r address; do patterns+=(-e "$address"); done < <(
  { git config user.email; security find-identity -p codesigning; } | grep -oE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]+' \
    | grep -v '@users\.noreply\.github\.com$' | sort -u)
status=0
while IFS= read -r file; do
  echo "${file#"$folder"/}: holds $(LC_ALL=C grep -aoFh "${patterns[@]}" "$file" | sort | uniq -c | sort -rn | awk '{print $2" ("$1" times)"}' | paste -sd, -)"
  status=1
done < <(LC_ALL=C grep -rlaF "${patterns[@]}" "$folder")
exit $status
