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

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"


def git(prefix, *args):
    try:
        return subprocess.run(["git"] + prefix + list(args), capture_output=True, text=True)
    except OSError:
        return None


ANSI_SIMPLE = {
    "a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n",
    "r": "\r", "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?",
}


def decode_ansi(body):
    out, k = [], 0
    while k < len(body):
        c = body[k]
        if c != "\\":
            out.append(c)
            k += 1
            continue
        k += 1
        if k >= len(body):
            break
        e = body[k]
        k += 1
        if e in ANSI_SIMPLE:
            out.append(ANSI_SIMPLE[e])
        elif e in "01234567":
            digits = e
            while k < len(body) and len(digits) < 3 and body[k] in "01234567":
                digits += body[k]
                k += 1
            out.append(chr(int(digits, 8) & 0xff))
        elif e in ("x", "u", "U"):
            limit = {"x": 2, "u": 4, "U": 8}[e]
            digits = ""
            while k < len(body) and len(digits) < limit and body[k] in "0123456789abcdefABCDEF":
                digits += body[k]
                k += 1
            try:
                out.append(chr(int(digits, 16)) if digits else e)
            except ValueError:
                out.append(e)
        elif e == "c" and k < len(body):
            out.append(chr(ord(body[k].upper()) & 0x1f))
            k += 1
        else:
            out.append("\\" + e)
    return "".join(out)


SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "mksh", "fish", "ash"}


def line_has_shell(cmd):
    try:
        words = shlex.split(cmd, posix=True)
    except ValueError:
        return True
    for w in words:
        if "=" in w and not w.startswith("-"):
            if all(c.isalnum() or c == "_" for c in w.split("=", 1)[0]) and not w[0].isdigit():
                continue
        if os.path.basename(w) in SHELLS:
            return True
    return False


def split_commands(text):
    parts, cur, quote, esc = [], [], None, False
    heredocs = []
    bad = False
    line_parts_start = 0
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        if esc:
            cur.append(ch)
            esc = False
            i += 1
        elif ch == "\\" and quote != "'":
            cur.append(ch)
            esc = True
            i += 1
        elif quote:
            cur.append(ch)
            if ch == quote:
                quote = None
            i += 1
        elif ch == "$" and i + 1 < n and text[i + 1] == "$":
            cur.append("$$")
            i += 2
        elif ch == "$" and i + 1 < n and text[i + 1] == "'":
            j = i + 2
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == "'":
                    break
                j += 1
            if j >= n:
                bad = True
                i = n
                continue
            cur.append(shlex.quote(decode_ansi(text[i + 2:j])))
            i = j + 1
        elif ch == "$" and i + 1 < n and text[i + 1] == '"':
            i += 1
        elif ch in ("'", '"'):
            quote = ch
            cur.append(ch)
            i += 1
        elif ch in "<>" or (ch == "&" and i + 1 < n and text[i + 1] == ">"):
            j = len(cur)
            while j > 0 and cur[j - 1].isdigit():
                j -= 1
            if j < len(cur) and (j == 0 or cur[j - 1].isspace()):
                del cur[j:]
            if ch == "&":
                op = "&>"
                i += 2
            else:
                start = i
                i += 1
                while i < n and text[i] in "<>&|":
                    i += 1
                op = text[start:i]
                if op == "<<" and i < n and text[i] == "-":
                    op = "<<-"
                    i += 1
            while i < n and text[i] in " \t\r":
                i += 1
            tstart = i
            if i < n and text[i] not in "\n;|&()<>":
                tq, te = None, False
                while i < n:
                    c = text[i]
                    if te:
                        te = False
                    elif c == "\\" and tq != "'":
                        te = True
                    elif tq:
                        if c == tq:
                            tq = None
                    elif c in ("'", '"'):
                        tq = c
                    elif c in " \t\r\n;|&()<>":
                        break
                    i += 1
                if tq or te:
                    bad = True
                if op in ("<<", "<<-"):
                    raw = text[tstart:i]
                    delim = raw.replace("\\", "").replace("'", "").replace('"', "")
                    heredocs.append((delim, op == "<<-"))
            elif op in ("<<", "<<-"):
                bad = True
        elif ch in "\n;|&()":
            parts.append("".join(cur))
            cur = []
            if ch == "\n" and heredocs:
                line_shell = line_has_shell(" ".join(parts[line_parts_start:]))
                body_start = i + 1
                i = body_start
                failed = False
                while heredocs:
                    delim, strip_tabs = heredocs.pop(0)
                    lines = []
                    found = False
                    while i < n:
                        end = text.find("\n", i)
                        if end == -1:
                            end = n
                        raw = text[i:end].rstrip("\r")
                        check = raw.lstrip("\t") if strip_tabs else raw
                        i = end + 1 if end < n else n
                        if check == delim:
                            found = True
                            break
                        if line_shell:
                            lines.append(raw)
                    if not found:
                        bad = True
                        failed = True
                        break
                    if line_shell and lines:
                        subparts, subbad = split_commands("\n".join(lines) + "\n")
                        parts.extend(subparts)
                        if subbad:
                            bad = True
                if failed:
                    i = body_start
                line_parts_start = len(parts)
                continue
            consumed_nl = ch == "\n"
            while i + 1 < n and text[i + 1] in "\n;|&()" and not (heredocs and text[i + 1] == "\n"):
                i += 1
                if text[i] == "\n":
                    consumed_nl = True
            i += 1
            if consumed_nl:
                line_parts_start = len(parts)
        elif ch == "#" and (not cur or cur[-1].isspace()):
            while i + 1 < n and text[i + 1] != "\n":
                i += 1
            i += 1
        else:
            cur.append(ch)
            i += 1
    parts.append("".join(cur))
    return parts, bad


cmd = os.environ.get("SIG_CMD", "")
parts, split_bad = split_commands(cmd)
pushes = []
parse_failed = split_bad
for seg in parts:
    try:
        words = shlex.split(seg, posix=True)
    except ValueError:
        parse_failed = True
        continue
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
    pushes.append((git_prefix, pos, delete_flag))


def dest_name(dst, current):
    if dst in ("HEAD", "@"):
        return current
    if dst.startswith("refs/heads/"):
        return dst[len("refs/heads/"):]
    if dst.startswith("refs/"):
        return None
    if dst.startswith("heads/"):
        return dst[len("heads/"):]
    return dst or None


def outgoing_base(prefix, tip_ref, updated_refs, remote):
    # Start before the pushed commits: the oldest outgoing commit's parent using
    # the remote refs not updated by this command plus updated refs' old values.
    prefix_ref = "refs/remotes/%s/" % remote
    baselines = []
    listing = git(prefix, "for-each-ref", "--format=%(refname)", prefix_ref)
    if listing is not None and listing.returncode == 0:
        for name in listing.stdout.splitlines():
            name = name.strip()
            if not name or name.endswith("/HEAD") or name in updated_refs:
                continue
            baselines.append(name)
    for ref in sorted(updated_refs):
        if not ref.startswith(prefix_ref) or ref.endswith("/HEAD"):
            continue
        prev = git(prefix, "rev-parse", "--verify", "--quiet", ref + "@{1}")
        if prev is not None and prev.returncode == 0 and prev.stdout.strip():
            baselines.append(prev.stdout.strip())
    argv = ["rev-list", "--first-parent", tip_ref]
    if baselines:
        argv += ["--not"] + baselines
    rl = git(prefix, *argv)
    if rl is None or rl.returncode != 0:
        return "%s..%s" % (EMPTY_TREE, tip_ref)
    commits = [line.strip() for line in rl.stdout.splitlines() if line.strip()]
    if not commits:
        return None
    par = git(prefix, "rev-parse", "--verify", "--quiet", commits[-1] + "^")
    base = par.stdout.strip() if par is not None and par.returncode == 0 and par.stdout.strip() else EMPTY_TREE
    return "%s..%s" % (base, tip_ref)


work = []
updated_refs = set()
any_delete = False
fallback = parse_failed
for prefix, pos, delete_flag in pushes:
    if delete_flag:
        any_delete = True
        continue
    if len(pos) < 2:
        fallback = True
        continue
    remote, specs = pos[0], pos[1:]
    geturl = git(prefix, "remote", "get-url", remote)
    remote_ok = geturl is not None and geturl.returncode == 0
    current = git(prefix, "symbolic-ref", "--quiet", "--short", "HEAD")
    current = current.stdout.strip() if current and current.returncode == 0 else None
    for spec in specs:
        s = spec[1:] if spec.startswith("+") else spec
        src, dst = s.split(":", 1) if ":" in s else (s, s)
        dest = dest_name(dst, current)
        if dest and dest.startswith("-"):
            dest = None
        ref = "refs/remotes/%s/%s" % (remote, dest) if dest and remote_ok else None
        if ref:
            updated_refs.add(ref)
        if not src:
            any_delete = True
            continue
        work.append((prefix, remote, remote_ok, src, ref))

out, tips = [], []
for prefix, remote, remote_ok, src, ref in work:
    tip_ref = None
    if ref:
        tip_res = git(prefix, "rev-parse", "--verify", "--quiet", ref)
        if tip_res is not None and tip_res.returncode == 0:
            prev = git(prefix, "rev-parse", "--verify", "--quiet", ref + "@{1}")
            if prev is not None and prev.returncode == 0:
                out.append("range\t%s@{1}..%s" % (ref, ref))
                tip_ref = ref
            else:
                rng = outgoing_base(prefix, ref, updated_refs, remote)
                if rng is None:
                    fallback = True
                else:
                    out.append("range\t%s" % rng)
                    tip_ref = ref
    if tip_ref is None:
        src_res = git(prefix, "rev-parse", "--verify", "--quiet", src)
        if src_res is not None and src_res.returncode == 0:
            if remote_ok:
                rng = outgoing_base(prefix, src, updated_refs, remote)
                if rng is None:
                    fallback = True
                else:
                    out.append("range\t%s" % rng)
                    tip_ref = src
            else:
                out.append("range\t%s..%s" % (EMPTY_TREE, src))
                tip_ref = src
    if tip_ref is None:
        fallback = True
        continue
    short_res = git(prefix, "rev-parse", "--short", tip_ref)
    short = short_res.stdout.strip() if short_res is not None and short_res.returncode == 0 else ""
    if short:
        tips.append(short)

if fallback:
    print("fallback\t")
elif not out and any_delete:
    print("skip\t")
for line in out:
    print(line)
if tips:
    print("tip\t" + " ".join(tips))
PY
}

PUSH_SKIP=0
PUSH_FALLBACK=0
if [ "$MODE" = push ]; then
  TARGETS=$(push_targets)
  if [ -n "$TARGETS" ]; then
    while IFS=$'\t' read -r kind val; do
      case "$kind" in
        range) RANGES+=("$val") ;;
        show) SHOW_REFS+=("$val") ;;
        tip) PUSH_TIP="$val" ;;
        skip) PUSH_SKIP=1 ;;
        fallback) PUSH_FALLBACK=1 ;;
      esac
    done <<<"$TARGETS"
  fi
fi
if [ "$PUSH_SKIP" = 1 ]; then
  exit 0
fi

# push_fallback — range for a bare push or an unresolved refspec.
push_fallback() {
  if git rev-parse --verify --quiet '@{u}@{1}' >/dev/null 2>&1; then
    # PostToolUse runs after the push, so @{u} already equals the pushed tip;
    # the commits this push sent are the ones its upstream reflog most recently added.
    RANGES+=('@{u}@{1}..@{u}')
  elif git rev-parse --verify --quiet HEAD^ >/dev/null 2>&1; then
    RANGES+=('HEAD^..HEAD')
  else
    SHOW_REFS+=(HEAD)
  fi
}
if [ "$PUSH_FALLBACK" = 1 ]; then
  push_fallback
fi
if [ "${#RANGES[@]}" -eq 0 ] && [ "${#SHOW_REFS[@]}" -eq 0 ]; then
  if [ "$MODE" = push ]; then
    push_fallback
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
