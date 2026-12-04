#!/bin/bash
set -euo pipefail
: "${RUNNER_TEMP:?RUNNER_TEMP required}"
state="$RUNNER_TEMP/civiccast-brief-signing-workdir.txt"
[ -f "$state" ] || exit 0
work=$(cat "$state")
case "$work" in "$RUNNER_TEMP"/civiccast-brief-sign.*) ;; *) echo 'Invalid owned signing workdir' >&2; exit 1 ;; esac
if [ -f "$work/search-list.txt" ]; then
  original=()
  while IFS= read -r line; do original+=("$line"); done < "$work/search-list.txt"
  security list-keychains -d user -s "${original[@]}" >/dev/null
fi
if [ -f "$work/signing.keychain-db" ]; then
  security delete-keychain "$work/signing.keychain-db" >/dev/null
fi
if [ -d "$work" ]; then
  chmod -R u+w "$work"
  rm -rf "$work"
fi
rm -f "$state"
echo 'Signing cleanup complete: temporary Keychain and decoded credential files removed.'
