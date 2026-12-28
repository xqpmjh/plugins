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
SCRIPT_DIR=$(CDPATH='' cd -P -- "$(dirname -- "$0")" && pwd)
[ -r "$SCRIPT_DIR/paths.sh" ] || exit 0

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
if [ "$MODE" != push ]; then
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
fi

. "$SCRIPT_DIR/paths.sh"
ROOT=${CLAUDE_PLUGIN_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}

RANGES=()
RANGE_REPOS=()
ENUM_RANGES=()
ENUM_REPOS=()
SHOW_REFS=()
SHOW_REPOS=()
FALLBACK_REPOS=()
PUSH_TIP=""
CWD_REPO=$(git rev-parse --show-toplevel 2>/dev/null)
[ -n "$CWD_REPO" ] || CWD_REPO=$PWD

# push_targets — for a push with explicit refspecs on a configured remote, print
# "range<TAB>REPO<TAB>A..B" / "fallback<TAB>REPO" / "tip<TAB>SHORT" for the
# pushed branches' remote-tracking refs. A bare or unresolved push asks for a
# fallback in its repository; a missing python3 prints nothing, and the caller
# falls back to the hook working directory's upstream range.
push_targets() {
  command -v python3 >/dev/null 2>&1 || return 0
  SIG_CMD="$CMD" python3 -I "$SCRIPT_DIR/push_targets.py" 2>/dev/null || true
}

valid_repo() {
  [ -n "$1" ] && [ -d "$1" ] || return 1
  case "$1" in *$'\t'*|*$'\n'*|*$'\r'*) return 1 ;; esac
  return 0
}

valid_range() {
  local left right
  case "$1" in *..*) ;; *) return 1 ;; esac
  left=${1%%..*}
  right=${1#*..}
  case "$left$right" in *..*) return 1 ;; esac
  [[ $left =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
  [[ $right =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
}

PUSH_SKIP=0
PUSH_FALLBACK=0
PUSH_INCOMPLETE=0
PUSH_INCOMPLETE_REASON=""
if [ "$MODE" = push ]; then
  TARGETS=$(push_targets)
  if [ -n "$TARGETS" ]; then
    while IFS=$'\t' read -r kind a b; do
      case "$kind" in
        range)
          if valid_repo "$a" && valid_range "$b"; then
            RANGES+=("$b")
            RANGE_REPOS+=("$a")
          else
            PUSH_SKIP=0
            PUSH_FALLBACK=1
          fi
          ;;
        enum)
          if valid_repo "$a" && valid_range "$b"; then
            ENUM_RANGES+=("$b")
            ENUM_REPOS+=("$a")
          else
            PUSH_SKIP=0
            PUSH_FALLBACK=1
          fi
          ;;
        show)
          if [[ $a == HEAD ]] || [[ $a =~ ^[0-9a-f]{4,64}$ ]]; then
            SHOW_REFS+=("$a")
            SHOW_REPOS+=("$CWD_REPO")
          else
            PUSH_SKIP=0
            PUSH_FALLBACK=1
          fi
          ;;
        tip)
          if [[ $a =~ ^[0-9a-f]{4,64}$ ]]; then
            PUSH_TIP="$a"
          else
            PUSH_SKIP=0
            PUSH_FALLBACK=1
          fi
          ;;
        skip)
          if [ -z "$a" ] && [ -z "$b" ] && [ "$PUSH_FALLBACK" = 0 ] && \
             [ "${#FALLBACK_REPOS[@]}" -eq 0 ] && [ "${#RANGES[@]}" -eq 0 ] && \
             [ "${#ENUM_RANGES[@]}" -eq 0 ] && [ "${#SHOW_REFS[@]}" -eq 0 ]; then
            PUSH_SKIP=1
          else
            PUSH_SKIP=0
            PUSH_FALLBACK=1
          fi
          ;;
        fallback)
          if [ -n "$a" ]; then
            if valid_repo "$a"; then
              FALLBACK_REPOS+=("$a")
            else
              PUSH_SKIP=0
              PUSH_FALLBACK=1
            fi
          else
            PUSH_FALLBACK=1
          fi
          ;;
        incomplete)
          if [ -z "$b" ]; then
            case "$a" in
              ''|cap|time)
                PUSH_INCOMPLETE=1
                PUSH_INCOMPLETE_REASON="$a"
                PUSH_SKIP=0
                ;;
              *)
                PUSH_SKIP=0
                PUSH_FALLBACK=1
                ;;
            esac
          else
            PUSH_SKIP=0
            PUSH_FALLBACK=1
          fi
          ;;
        *)
          PUSH_SKIP=0
          PUSH_FALLBACK=1
          ;;
      esac
    done <<<"$TARGETS"
  fi
fi
if [ "$PUSH_SKIP" = 1 ]; then
  exit 0
fi

# push_fallback REPO — range for a bare push or an unresolved refspec.
push_fallback() {
  local repo=$1
  if git -C "$repo" rev-parse --verify --quiet '@{u}@{1}' >/dev/null 2>&1; then
    # PostToolUse runs after the push, so @{u} already equals the pushed tip;
    # the commits this push sent are the ones its upstream reflog most recently added.
    RANGES+=('@{u}@{1}..@{u}')
    RANGE_REPOS+=("$repo")
  elif git -C "$repo" rev-parse --verify --quiet HEAD^ >/dev/null 2>&1; then
    RANGES+=('HEAD^..HEAD')
    RANGE_REPOS+=("$repo")
  else
    SHOW_REFS+=(HEAD)
    SHOW_REPOS+=("$repo")
  fi
}
if [ "$PUSH_FALLBACK" = 1 ]; then
  push_fallback "$CWD_REPO"
fi
if [ "${#FALLBACK_REPOS[@]}" -gt 0 ]; then
  for repo in "${FALLBACK_REPOS[@]}"; do
    push_fallback "$repo"
  done
fi
if [ "${#ENUM_RANGES[@]}" -gt 0 ]; then
  for i in "${!ENUM_RANGES[@]}"; do
    RANGES+=("${ENUM_RANGES[$i]}")
    RANGE_REPOS+=("${ENUM_REPOS[$i]}")
  done
fi
if [ "${#RANGES[@]}" -eq 0 ] && [ "${#SHOW_REFS[@]}" -eq 0 ]; then
  if [ "$MODE" = push ]; then
    push_fallback "$CWD_REPO"
  elif git -C "$CWD_REPO" rev-parse --verify --quiet HEAD^ >/dev/null 2>&1; then
    RANGES=('HEAD^..HEAD')
    RANGE_REPOS+=("$CWD_REPO")
  else
    SHOW_REFS=(HEAD)
    SHOW_REPOS+=("$CWD_REPO")
  fi
fi
SCAN_REPOS=()
add_scan_repo() {
  local r=$1 existing
  if [ "${#SCAN_REPOS[@]}" -gt 0 ]; then
    for existing in "${SCAN_REPOS[@]}"; do
      [ "$existing" = "$r" ] && return 0
    done
  fi
  SCAN_REPOS+=("$r")
}
if [ "${#RANGE_REPOS[@]}" -gt 0 ]; then
  for repo in "${RANGE_REPOS[@]}"; do add_scan_repo "$repo"; done
fi
if [ "${#SHOW_REPOS[@]}" -gt 0 ]; then
  for repo in "${SHOW_REPOS[@]}"; do add_scan_repo "$repo"; done
fi
SCAN_REPO=$CWD_REPO
if [ "${#SCAN_REPOS[@]}" -gt 0 ]; then
  SCAN_REPO=${SCAN_REPOS[0]}
fi
MULTI_REPO=0
[ "${#SCAN_REPOS[@]}" -gt 1 ] && MULTI_REPO=1

TMP=$(mktemp -d "${TMPDIR:-/tmp}/sig.XXXXXX" 2>/dev/null) || exit 0
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/a" || exit 0
: >"$TMP/map"

# collect_files_for_repo REPO — changed file names for one repository's targets.
collect_files_for_repo() {
  local repo=$1 i r ref
  for i in "${!RANGES[@]}"; do
    [ "${RANGE_REPOS[$i]}" = "$repo" ] || continue
    r=${RANGES[$i]}
    git -C "$repo" -c core.quotepath=false diff --no-ext-diff --no-textconv --name-only --diff-filter=ACMR "$r" 2>/dev/null
  done
  for i in "${!SHOW_REFS[@]}"; do
    [ "${SHOW_REPOS[$i]}" = "$repo" ] || continue
    ref=${SHOW_REFS[$i]}
    git -C "$repo" -c core.quotepath=false show --root --name-only --pretty=format: --diff-filter=ACMR "$ref" 2>/dev/null
  done
}

# added_lines_for_repo REPO PATH — introduced lines for one repository's targets.
added_lines_for_repo() {
  local repo=$1 path=$2 i r ref
  {
    for i in "${!RANGES[@]}"; do
      [ "${RANGE_REPOS[$i]}" = "$repo" ] || continue
      r=${RANGES[$i]}
      git -C "$repo" diff --no-color --no-ext-diff --no-textconv --unified=0 "$r" -- ":(literal,top)$path" 2>/dev/null
    done
    for i in "${!SHOW_REFS[@]}"; do
      [ "${SHOW_REPOS[$i]}" = "$repo" ] || continue
      ref=${SHOW_REFS[$i]}
      git -C "$repo" show --root --no-color --no-ext-diff --no-textconv --unified=0 --pretty=format: "$ref" -- ":(literal,top)$path" 2>/dev/null
    done
  } | sed -n '/^@@/,$p' | grep '^\+' | sed 's/^+//'
}

# map_display IDX — root-relative path, prefixed with its repository when >1 repo.
map_display() {
  awk -F'\t' -v k="$1" -v multi="$MULTI_REPO" '$1 == k {
    p=$0
    sub(/^[^\t]*\t/, "", p)
    repo=p
    sub(/\t.*/, "", repo)
    sub(/^[^\t]*\t/, "", p)
    if (multi == 1) print repo "/" p; else print p
    exit
  }' "$TMP/map"
}

n=0
TRUNCATED=0
for repo in "${SCAN_REPOS[@]}"; do
  files=$(collect_files_for_repo "$repo" | awk 'NF && !seen[$0]++')
  [ -n "$files" ] || continue
  if [ "$n" -ge 200 ]; then
    TRUNCATED=1
    break
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    n=$((n + 1))
    if [ "$n" -gt 200 ]; then
      TRUNCATED=1
      break
    fi
    added_lines_for_repo "$repo" "$f" >"$TMP/a/$n" 2>/dev/null
    if [ -s "$TMP/a/$n" ]; then
      printf '%s\t%s\t%s\n' "$n" "$repo" "$f" >>"$TMP/map"
    else
      rm -f "$TMP/a/$n"
    fi
  done <<<"$files"
done

if [ ! -s "$TMP/map" ]; then
  if [ "$PUSH_INCOMPLETE" = 1 ]; then
    incomplete_reason=""
    case "$PUSH_INCOMPLETE_REASON" in
      cap) incomplete_reason=" (target cap)" ;;
      time) incomplete_reason=" (time limit)" ;;
    esac
    {
      echo "sensitive-info-guard: $MODE scan incomplete. Not all pushed refs were scanned$incomplete_reason."
      echo "Review the remaining pushed refs manually."
    } >&2
    exit 2
  fi
  exit 0
fi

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
    while IFS=$'\t' read -r idx repo path; do
      if grep -Fiq -- "$literal" "$TMP/a/$idx" 2>/dev/null; then
        if [ "$MULTI_REPO" = 1 ]; then disp="$repo/$path"; else disp="$path"; fi
        LITERALS="${LITERALS}${disp}  ${label}"$'\n'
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
        path=$(map_display "$idx")
        [ -n "$path" ] && printf '%s  %s\n' "$path" "$rule"
      done | sort -u)
  fi
fi

# --- deterministic layer 3: personal-data shapes (scripts/shapes.awk) -------
# Labels are skipped via SIG_SHAPES_OFF or each repository's own ignore file.
SHAPES=""
if [ -f "$ROOT/scripts/shapes.awk" ] && command -v awk >/dev/null 2>&1; then
  : >"$TMP/shapes"
  for repo in "${SCAN_REPOS[@]}"; do
    repo_files=()
    while IFS=$'\t' read -r idx r path; do
      [ "$r" = "$repo" ] && repo_files+=("$TMP/a/$idx")
    done <"$TMP/map"
    if [ "${#repo_files[@]}" -gt 0 ]; then
      IGNORE=""
      TOPDIR=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)
      [ -n "$TOPDIR" ] && [ -f "$TOPDIR/.sensitive-info-guard-ignore" ] && IGNORE=$TOPDIR/.sensitive-info-guard-ignore
      awk -v off="${SIG_SHAPES_OFF:-}" -v ignore="$IGNORE" -f "$ROOT/scripts/shapes.awk" "${repo_files[@]}" 2>/dev/null |
        while IFS=$'\t' read -r idx label; do
          [ -n "$idx" ] || continue
          path=$(map_display "$idx")
          [ -n "$path" ] && printf '%s  %s\n' "$path" "$label"
        done >>"$TMP/shapes"
    fi
  done
  SHAPES=$(sort -u "$TMP/shapes" 2>/dev/null)
fi

if [ -z "$LITERALS$SECRETS$SHAPES" ]; then
  if [ "$PUSH_INCOMPLETE" = 1 ]; then
    incomplete_reason=""
    case "$PUSH_INCOMPLETE_REASON" in
      cap) incomplete_reason=" (target cap)" ;;
      time) incomplete_reason=" (time limit)" ;;
    esac
    {
      echo "sensitive-info-guard: $MODE scan incomplete. Not all pushed refs were scanned$incomplete_reason."
      echo "Review the remaining pushed refs manually."
    } >&2
    exit 2
  fi
  [ "$TRUNCATED" = 1 ] && echo "sensitive-info-guard: scan truncated at 200 changed files; later files were not scanned." >&2
  exit 0
fi

SHORT=$(git -C "$SCAN_REPO" rev-parse --short HEAD 2>/dev/null)
if [ -n "$PUSH_TIP" ]; then
  SHORT="$PUSH_TIP"
fi
{
  echo "sensitive-info-guard: $MODE ${SHORT:-?} has matches. Values are not printed."
  if [ "$PUSH_INCOMPLETE" = 1 ]; then
    echo "Note: not all pushed refs were scanned (${PUSH_INCOMPLETE_REASON:-cap} limit reached)."
  fi
  if [ "$TRUNCATED" = 1 ]; then
    echo "Note: scan stopped after 200 changed files; later files were not scanned."
  fi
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
