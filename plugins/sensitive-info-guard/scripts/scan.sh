#!/bin/bash
# sensitive-info-guard — deterministic scan of what a commit or push is about to send out.
#
# Wired to PostToolUse for `git commit` and `git push`. It reads the diff, never the
# repository state, and never rewrites anything. Findings carry a rule label and a
# location only: a matched value is never printed, so the report itself cannot leak.
#
# Exit 2 wakes the session (asyncRewake). Every other path exits 0, so a missing tool,
# a malformed payload or an unexpected failure can never block a commit or a push.

set -uo pipefail

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"
export PATH

[ -t 0 ] && exit 0

INPUT=$(cat 2>/dev/null) || exit 0
[ -n "${INPUT:-}" ] || exit 0

command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)

case "$CMD" in
  *commit*) MODE=commit ;;
  *push*) MODE=push ;;
  *) exit 0 ;;
esac

[ -n "$CWD" ] && [ -d "$CWD" ] && cd "$CWD" 2>/dev/null || exit 0
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

ROOT=${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
DATA=${CLAUDE_PLUGIN_DATA:-${HOME:-}/.claude/plugins/data/sensitive-info-guard}
DENYLIST=${SIG_DENYLIST:-$DATA/denylist.txt}

if [ "$MODE" = push ] && git rev-parse --verify --quiet '@{u}@{1}' >/dev/null 2>&1; then
  # PostToolUse runs after the push, so @{u} already equals the pushed tip; the
  # commits this push sent are the ones its upstream reflog most recently added.
  RANGE='@{u}@{1}..@{u}'
  FILES=$(git -c core.quotepath=false diff --no-ext-diff --no-textconv --name-only --diff-filter=ACMR "$RANGE" 2>/dev/null)
elif git rev-parse --verify --quiet HEAD^ >/dev/null 2>&1; then
  RANGE='HEAD^..HEAD'
  FILES=$(git -c core.quotepath=false diff --no-ext-diff --no-textconv --name-only --diff-filter=ACMR "$RANGE" 2>/dev/null)
else
  RANGE=""
  FILES=$(git -c core.quotepath=false show --root --name-only --pretty=format: --diff-filter=ACMR HEAD 2>/dev/null)
fi

[ -n "$FILES" ] || exit 0

TMP=$(mktemp -d "${TMPDIR:-/tmp}/sig.XXXXXX" 2>/dev/null) || exit 0
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/a" || exit 0
: >"$TMP/map"

# added_lines PATH — the lines this commit or push introduces, without the diff markers.
added_lines() {
  if [ -n "$RANGE" ]; then
    git diff --no-color --no-ext-diff --no-textconv --unified=0 "$RANGE" -- ":(literal,top)$1" 2>/dev/null
  else
    git show --root --no-color --no-ext-diff --no-textconv --unified=0 --pretty=format: HEAD -- ":(literal,top)$1" 2>/dev/null
  fi | sed -n '/^@@/,$p' | grep '^\+' | sed 's/^+//'
}

n=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  n=$((n + 1))
  [ "$n" -gt 200 ] && break
  added_lines "$f" >"$TMP/a/$n" 2>/dev/null
  if [ -s "$TMP/a/$n" ]; then
    printf '%s\t%s\n' "$n" "$f" >>"$TMP/map"
  else
    rm -f "$TMP/a/$n"
  fi
done <<<"$FILES"

[ -s "$TMP/map" ] || exit 0

# --- deterministic layer 1: owner-supplied literals -------------------------
# Format: <label><TAB><literal>. A line without a tab is skipped, because the label is
# what gets printed and a malformed line would otherwise print the value itself.
LITERALS=""
if [ -f "$DENYLIST" ]; then
  while IFS=$'\t' read -r label literal; do
    label=${label%$'\r'}
    literal=${literal%$'\r'}
    case "$label" in ''|'#'*) continue ;; esac
    [ -n "$literal" ] || continue
    while IFS=$'\t' read -r idx path; do
      if grep -Fiq -- "$literal" "$TMP/a/$idx" 2>/dev/null; then
        LITERALS="${LITERALS}${path}  ${label}"$'\n'
      fi
    done <"$TMP/map"
  done <"$DENYLIST"
fi

# --- deterministic layer 2: credential shapes -------------------------------
SECRETS=""
if command -v betterleaks >/dev/null 2>&1; then
  case "$(betterleaks --version 2>/dev/null)" in
    2.*)
      REPORT=$(betterleaks --redact --no-banner --silent -o - "$TMP/a" 2>/dev/null)
      FILTER='.findings[]? | "\(.location.path)\t\(.rule_id)"'
      ;;
    *)
      REPORT=$(betterleaks dir --redact --no-banner --report-format json --report-path - "$TMP/a" 2>/dev/null)
      FILTER='.[] | "\(.File)\t\(.RuleID)"'
      ;;
  esac
  if [ -n "$REPORT" ]; then
    SECRETS=$(printf '%s' "$REPORT" | jq -r "$FILTER" 2>/dev/null |
      while IFS=$'\t' read -r file rule; do
        [ -n "$file" ] || continue
        idx=$(basename "$file")
        path=$(awk -F'\t' -v k="$idx" '$1 == k { print substr($0, index($0, "\t") + 1); exit }' "$TMP/map")
        [ -n "$path" ] && printf '%s  %s\n' "$path" "$rule"
      done | sort -u)
  fi
fi

# --- deterministic layer 3: personal-data shapes (scripts/shapes.awk) -------
# Labels are skipped via SIG_SHAPES_OFF or .sensitive-info-guard-ignore in the repo root.
SHAPES=""
if [ -f "$ROOT/scripts/shapes.awk" ] && command -v awk >/dev/null 2>&1; then
  IGNORE=""
  TOPDIR=$(git rev-parse --show-toplevel 2>/dev/null)
  [ -n "$TOPDIR" ] && [ -f "$TOPDIR/.sensitive-info-guard-ignore" ] && IGNORE=$TOPDIR/.sensitive-info-guard-ignore
  SHAPES=$(awk -v off="${SIG_SHAPES_OFF:-}" -v ignore="$IGNORE" -f "$ROOT/scripts/shapes.awk" "$TMP"/a/* 2>/dev/null |
    while IFS=$'\t' read -r idx label; do
      [ -n "$idx" ] || continue
      path=$(awk -F'\t' -v k="$idx" '$1 == k { print substr($0, index($0, "\t") + 1); exit }' "$TMP/map")
      [ -n "$path" ] && printf '%s  %s\n' "$path" "$label"
    done | sort -u)
fi

[ -n "$LITERALS$SECRETS$SHAPES" ] || exit 0

SHORT=$(git rev-parse --short HEAD 2>/dev/null)
{
  echo "sensitive-info-guard: $MODE ${SHORT:-?} has matches. Values are not printed."
  echo
  if [ -n "$LITERALS" ]; then
    echo "Personal literals (from the local denylist):"
    printf '%s' "$LITERALS" | sed 's/^/  /'
    echo
  fi
  if [ -n "$SECRETS" ]; then
    echo "Credential-shaped (betterleaks):"
    printf '%s\n' "$SECRETS" | sed 's/^/  /'
    echo
  fi
  if [ -n "$SHAPES" ]; then
    echo "Personal-data shapes (built-in):"
    printf '%s\n' "$SHAPES" | sed 's/^/  /'
    echo
  fi
  echo "Each line is a file and the rule it matched; decide per line whether to keep it."
  echo "For the semantic pass (browsing traces, work habits used as examples, others' personal data),"
  echo "read ${ROOT}/skills/review/SKILL.md and follow it."
} >&2

exit 2
