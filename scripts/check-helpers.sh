#!/bin/bash
# Fails unless the app at $1 carries parola and parola-mcp in Contents/Helpers and both answer --version.
set -uo pipefail

app="${1:?usage: scripts/check-helpers.sh <path to Parola.app>}"

answer() {
  if [ -x /usr/bin/timeout ]; then
    /usr/bin/timeout 30 "$1" --version </dev/null 2>/dev/null
  else
    "$1" --version </dev/null 2>/dev/null
  fi
}

status=0
for tool in parola parola-mcp; do
  helper="$app/Contents/Helpers/$tool"
  if [ ! -x "$helper" ]; then
    echo "✘ $helper is missing" >&2
    status=1
    continue
  fi
  line="$(answer "$helper" | head -1)"
  if [[ "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+\ \(build\  ]]; then
    echo "$tool $line"
  else
    echo "✘ $tool --version answered '${line:-nothing}' instead of a version" >&2
    status=1
  fi
done
exit $status
