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

RANGES=()
SHOW_REFS=()
PUSH_TIP=""

# push_targets — for a push with explicit refspecs on a configured remote, print
# "range<TAB>A..B" / "show<TAB>REF" / "tip<TAB>SHORT" for the pushed branches'
# remote-tracking refs. Prints nothing when there is no explicit refspec or the
# command cannot be parsed; the caller then falls back to the upstream range.
push_targets() {
  command -v python3 >/dev/null 2>&1 || return 0
  SIG_CMD="$CMD" python3 -I - <<'PY' 2>/dev/null || true
import os, shlex, subprocess, sys

prefix = []

def git(*args):
    try:
        return subprocess.run(["git"] + prefix + list(args), capture_output=True, text=True)
    except OSError:
        return None

cmd = os.environ.get("SIG_CMD", "")
try:
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|()")
    lex.whitespace_split = True
    tokens = list(lex)
except ValueError:
    sys.exit(0)
commands, cur = [], []
for tok in tokens:
    if tok in ("&&", "||", ";", "|", "&", "(", ")"):
        if cur:
            commands.append(cur)
            cur = []
    else:
        cur.append(tok)
if cur:
    commands.append(cur)

remote = None
specs = []
delete = False
for words in commands:
    k = 0
    while k < len(words) and "=" in words[k] and not words[k].startswith("-"):
        name = words[k].split("=", 1)[0]
        if not name or not all(c.isalnum() or c == "_" for c in name) or name[0].isdigit():
            break
        k += 1
    if k >= len(words) or os.path.basename(words[k]) not in ("git", "git.exe"):
        continue
    git_words = words[k + 1:]
    g = 0
    git_prefix = []
    while g < len(git_words) and git_words[g].startswith("-"):
        opt = git_words[g]
        if opt in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"):
            if g + 1 < len(git_words):
                git_prefix.extend([opt, git_words[g + 1]])
            g += 2
        else:
            g += 1
    if g >= len(git_words) or git_words[g] != "push":
        continue
    args = git_words[g + 1:]
    pos = []
    delete_flag = False
    take_value = {"--repo", "-o", "--push-option", "--receive-pack", "--exec", "--upload-pack"}
    j = 0
    while j < len(args):
        a = args[j]
        if a == "--":
            pos.extend(args[j + 1:])
            break
        if a in ("--delete", "-d"):
            delete_flag = True
            j += 1
            continue
        if a.startswith("-"):
            j += 2 if a in take_value else 1
            continue
        pos.append(a)
        j += 1
    prefix = git_prefix
    remote = pos[0] if pos else None
    specs = pos[1:]
    delete = delete_flag

if delete:
    print("skip\t")
    sys.exit(0)
if not specs or not remote:
    sys.exit(0)
geturl = git("remote", "get-url", remote)
if geturl is None or geturl.returncode != 0:
    sys.exit(0)
current = git("symbolic-ref", "--quiet", "--short", "HEAD")
current = current.stdout.strip() if current and current.returncode == 0 else None
out, tips, saw_delete = [], [], False
for spec in specs:
    s = spec[1:] if spec.startswith("+") else spec
    src, dst = s.split(":", 1) if ":" in s else (s, s)
    if not src:
        saw_delete = True
        continue
    if dst.startswith("refs/heads/"):
        dest = dst[len("refs/heads/"):]
    elif dst.startswith("refs/"):
        continue
    elif dst == "HEAD":
        if not current:
            continue
        dest = current
    else:
        dest = dst
    if not dest or dest.startswith("-"):
        continue
    ref = "refs/remotes/%s/%s" % (remote, dest)
    tip_res = git("rev-parse", "--verify", "--quiet", ref)
    if tip_res is None or tip_res.returncode != 0:
        continue
    short_res = git("rev-parse", "--short", ref)
    short = short_res.stdout.strip() if short_res is not None and short_res.returncode == 0 else ""
    prev_res = git("rev-parse", "--verify", "--quiet", ref + "@{1}")
    parent_res = git("rev-parse", "--verify", "--quiet", ref + "^")
    if prev_res is not None and prev_res.returncode == 0:
        out.append("range\t%s@{1}..%s" % (ref, ref))
    elif parent_res is not None and parent_res.returncode == 0:
        out.append("range\t%s^..%s" % (ref, ref))
    else:
        out.append("show\t%s" % ref)
    if short:
        tips.append(short)
if not out and saw_delete:
    print("skip\t")
for line in out:
    print(line)
if tips:
    print("tip\t" + " ".join(tips))
PY
}

PUSH_SKIP=0
if [ "$MODE" = push ]; then
  TARGETS=$(push_targets)
  if [ -n "$TARGETS" ]; then
    while IFS=$'\t' read -r kind val; do
      case "$kind" in
        range) RANGES+=("$val") ;;
        show) SHOW_REFS+=("$val") ;;
        tip) PUSH_TIP="$val" ;;
        skip) PUSH_SKIP=1 ;;
      esac
    done <<<"$TARGETS"
  fi
fi
if [ "$PUSH_SKIP" = 1 ]; then
  exit 0
fi

if [ "${#RANGES[@]}" -eq 0 ] && [ "${#SHOW_REFS[@]}" -eq 0 ]; then
  if [ "$MODE" = push ] && git rev-parse --verify --quiet '@{u}@{1}' >/dev/null 2>&1; then
    # PostToolUse runs after the push, so @{u} already equals the pushed tip;
    # the commits this push sent are the ones its upstream reflog most recently added.
    RANGES=('@{u}@{1}..@{u}')
  elif git rev-parse --verify --quiet HEAD^ >/dev/null 2>&1; then
    RANGES=('HEAD^..HEAD')
  else
    SHOW_REFS=(HEAD)
  fi
fi

# collect_files — changed file names across all ranges and single-commit refs.
collect_files() {
  local r ref
  if [ "${#RANGES[@]}" -gt 0 ]; then
    for r in "${RANGES[@]}"; do
      git -c core.quotepath=false diff --no-ext-diff --no-textconv --name-only --diff-filter=ACMR "$r" 2>/dev/null
    done
  fi
  if [ "${#SHOW_REFS[@]}" -gt 0 ]; then
    for ref in "${SHOW_REFS[@]}"; do
      git -c core.quotepath=false show --root --name-only --pretty=format: --diff-filter=ACMR "$ref" 2>/dev/null
    done
  fi
}
FILES=$(collect_files | awk 'NF && !seen[$0]++')

[ -n "$FILES" ] || exit 0

TMP=$(mktemp -d "${TMPDIR:-/tmp}/sig.XXXXXX" 2>/dev/null) || exit 0
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/a" || exit 0
: >"$TMP/map"

# added_lines PATH — the lines these commits introduce, without the diff markers.
added_lines() {
  {
    local r ref
    if [ "${#RANGES[@]}" -gt 0 ]; then
      for r in "${RANGES[@]}"; do
        git diff --no-color --no-ext-diff --no-textconv --unified=0 "$r" -- ":(literal,top)$1" 2>/dev/null
      done
    fi
    if [ "${#SHOW_REFS[@]}" -gt 0 ]; then
      for ref in "${SHOW_REFS[@]}"; do
        git show --root --no-color --no-ext-diff --no-textconv --unified=0 --pretty=format: "$ref" -- ":(literal,top)$1" 2>/dev/null
      done
    fi
  } | sed -n '/^@@/,$p' | grep '^\+' | sed 's/^+//'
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
if [ -n "$PUSH_TIP" ]; then
  SHORT="$PUSH_TIP"
fi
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
