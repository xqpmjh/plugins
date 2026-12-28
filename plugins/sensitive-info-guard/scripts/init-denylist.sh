#!/bin/bash
# sensitive-info-guard — write a starter denylist from local identity.
#
# Collects values from this machine only. No model call, no network, and no value is
# printed: the output names the file and the number of entries. Entries are
# "<label><TAB><literal>", one per line; edit or delete any line afterwards.

set -uo pipefail

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

SCRIPT_DIR=$(CDPATH='' cd -P -- "$(dirname -- "$0")" && pwd)
if [ ! -r "$SCRIPT_DIR/paths.sh" ]; then
  echo "missing shared path helper: $SCRIPT_DIR/paths.sh" >&2
  exit 1
fi
. "$SCRIPT_DIR/paths.sh"
OUT=$DENYLIST

if [ -f "$OUT" ] && [ "$FORCE" != 1 ]; then
  echo "denylist already exists: $OUT" >&2
  echo "re-run with --force to replace it" >&2
  exit 1
fi

umask 077
mkdir -p "$(dirname "$OUT")" 2>/dev/null || exit 1

TMP=$(mktemp "${TMPDIR:-/tmp}/sig-deny.XXXXXX" 2>/dev/null) || exit 1
trap 'rm -f "$TMP"' EXIT

add() {
  [ -n "${2:-}" ] || return 0
  printf '%s\t%s\n' "$1" "$2" >>"$TMP"
}

add own-login "$(id -un 2>/dev/null)"

if command -v id >/dev/null 2>&1; then
  full=$(id -F 2>/dev/null)
  [ "$full" != "$(id -un 2>/dev/null)" ] && add real-name "$full"
fi

add home-path "${HOME:-}"

host=$(scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null)
add work-host "$host"

if command -v git >/dev/null 2>&1; then
  email=$(git config --global --get user.email 2>/dev/null)
  case "$email" in
    ''|*noreply*) ;;
    *) add personal-email "$email" ;;
  esac
  name=$(git config --global --get user.name 2>/dev/null)
  add git-user-name "$name"
fi

[ -s "$TMP" ] || { echo "nothing to collect; no denylist written" >&2; exit 1; }

{
  echo "# sensitive-info-guard denylist"
  echo "# Format: <label><TAB><literal>. The label is printed; the literal never is."
  echo "# Delete a line to stop matching it. Paths match case-insensitively as substrings."
  cat "$TMP"
} >"$OUT" || exit 1
chmod 600 "$OUT" 2>/dev/null || exit 1

count=$(awk -F'\t' '!/^#/ && NF >= 2 && length($2) > 0 { n++ } END { print n + 0 }' "$OUT" 2>/dev/null)
echo "wrote $OUT (${count:-0} entries)"
