#!/usr/bin/env bash
# Dependency-free checks for the Prompt History Bar package.
# Everything runs under a throwaway HOME; the real ~/.claude is never touched.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SCRIPTS="$ROOT/skills/prompt-history-bar/scripts"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/phb-test.XXXXXX")"
HOME_DIR="$WORK/home"
PROJ="$WORK/project"
OTHER="$WORK/other"
CONFIG="$HOME_DIR/.claude"
mkdir -p "$CONFIG/paste-cache" "$PROJ" "$OTHER"

export HOME="$HOME_DIR"
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE COLUMNS CLAUDE_HISTORY_STYLE
unset CLAUDE_HISTORY_LANG CLAUDE_HISTORY_PASTE CLAUDE_HISTORY_WIDTH

pass=0
fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
no() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

PASTE_HASH="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
printf 'secret first line\nsecond line\n' > "$CONFIG/paste-cache/$PASTE_HASH.txt"
PROMPT_HASH="fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
printf '[itdev@host ssl]$ make install\ninstalled\n' > "$CONFIG/paste-cache/$PROMPT_HASH.txt"
BAD_HASH="00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
printf 'binary paste first line\n\xff\xfe broken\n' > "$CONFIG/paste-cache/$BAD_HASH.txt"

python3 - "$CONFIG/history.jsonl" "$PROJ" "$OTHER" "$PASTE_HASH" "$PROMPT_HASH" "$BAD_HASH" <<'PY'
import json
import sys
import time

path, proj, other, digest, prompt_digest, bad_digest = sys.argv[1:7]
now = int(time.time() * 1000)
rows = [
    (other, "other project prompt", {}),
    (proj, "second prompt: 中文测试 with a longer tail", {}),
    (proj, "[Pasted text #1 +2 lines] why does this fail", {"1": {"contentHash": digest}}),
    (proj, "[Image #1]", {}),
    (proj, "[Image #2] check the layout", {}),
    (proj, "[Pasted text #3 +2 lines] deploy the box", {"3": {"contentHash": prompt_digest}}),
    (proj, "[Pasted text #4 +2 lines] binary paste", {"4": {"contentHash": bad_digest}}),
    (proj, "[root@host ~]# systemctl restart nginx", {}),
    (proj, "CPU% is high", {}),
    (proj, "~/proj on  main ❯ cargo test", {}),
    (proj, "newest prompt", {}),
]
with open(path, "w", encoding="utf-8") as fh:
    for i, (project, display, pastes) in enumerate(rows):
        fh.write(json.dumps({
            "display": display,
            "project": project,
            "sessionId": "test",
            "timestamp": now - (len(rows) - 1 - i) * 60000,
            "pastedContents": pastes,
        }, ensure_ascii=False) + "\n")
PY

SAMPLE="$(python3 - "$PROJ" <<'PY'
import json
import sys
print(json.dumps({
    "model": {"display_name": "Claude"},
    "workspace": {"current_dir": sys.argv[1]},
    "context_window": {"total_input_tokens": 42000, "context_window_size": 200000},
    "effort": {"level": "high"},
}))
PY
)"

render() {
  printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py"
}

# --- rendering ---------------------------------------------------------------
OUT="$(render)"
check "renders four rows" '[ "$(printf "%s\n" "$OUT" | wc -l | tr -d " ")" = "4" ]'
check "shows the newest project prompt" 'printf "%s" "$OUT" | grep -q "newest prompt"'
check "does not show another project's prompt" '! printf "%s" "$OUT" | grep -q "other project prompt"'
check "width stays at or below 100 cells" 'printf "%s" "$OUT" | python3 -c "
import sys, unicodedata, re
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
for line in sys.stdin.read().splitlines():
    w = sum(2 if unicodedata.east_asian_width(c) in (\"W\", \"F\") else 1 for c in ansi.sub(\"\", line))
    assert w <= 100, (w, line)
"'
# One column starts right after the left rows instead of the pane edge, and may
# use all the remaining width (more than the 60-cell two-column cap).
ONE_OUT="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "a single column follows the left rows, not the pane edge" 'printf "%s" "$ONE_OUT" | python3 -c "
import sys
rows = [l for l in sys.stdin.read().splitlines() if \"❯\" in l]
assert rows and all(l.index(\"❯\") < 100 - 60 for l in rows), rows
"'
COLUMNS_OUT="$(printf '%s' "$SAMPLE" | COLUMNS=40 python3 "$SCRIPTS/statusline.py")"
check "uses COLUMNS when tmux is absent" 'printf "%s" "$COLUMNS_OUT" | python3 -c "
import sys, unicodedata, re
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
for line in sys.stdin.read().splitlines():
    w = sum(2 if unicodedata.east_asian_width(c) in (\"W\", \"F\") else 1 for c in ansi.sub(\"\", line))
    assert w <= 40, (w, line)
"'
check "english labels by default" 'printf "%s" "$OUT" | grep -Eq " · (now|[0-9]+m|[0-9]+h|[0-9]+d)"'
check "chinese labels with CLAUDE_HISTORY_LANG=zh" 'printf "%s" "$SAMPLE" | CLAUDE_HISTORY_WIDTH=100 CLAUDE_HISTORY_LANG=zh python3 "$SCRIPTS/statusline.py" | grep -q "刚刚"'

# A long path is shown whole when the pane has room, and elided otherwise.
LONG_DIR="$PROJ/aaaaaaaaaa/bbbbbbbbbb/cccccccccc/dddddddddd/eeeeeeeeee"
LONG_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1]}}))' "$LONG_DIR")"
check "a long path is not elided when the pane is wide" 'printf "%s" "$LONG_SAMPLE" | CLAUDE_HISTORY_WIDTH=260 python3 "$SCRIPTS/statusline.py" | grep -qF "$LONG_DIR"'
check "a long path is elided when the pane is narrower than the path" '! printf "%s" "$LONG_SAMPLE" | CLAUDE_HISTORY_WIDTH=50 python3 "$SCRIPTS/statusline.py" | grep -qF "$LONG_DIR"'

# A wide pane spreads history over up to five columns, capped by width and rows.
MULTI="$WORK/multi"
mkdir -p "$MULTI"
python3 - "$CONFIG/history.jsonl" "$MULTI" <<'PY'
import json
import sys
import time

path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
with open(path, "a", encoding="utf-8") as fh:
    for i in range(20):
        fh.write(json.dumps({
            "display": "multi entry %02d" % i,
            "project": proj,
            "sessionId": "multi",
            "timestamp": now - (19 - i) * 60000,
            "pastedContents": {},
        }) + "\n")
PY
MULTI_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1]}}))' "$MULTI")"
MULTI_WIDE="$(printf '%s' "$MULTI_SAMPLE" | CLAUDE_HISTORY_WIDTH=300 python3 "$SCRIPTS/statusline.py")"
check "a wide pane uses five history columns" 'printf "%s" "$MULTI_WIDE" | python3 -c "
import re, sys
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
rows = [ansi.sub(\"\", l) for l in sys.stdin.read().splitlines()]
row = [l for l in rows if \"multi entry 19\" in l]
assert row and row[0].count(\"❯\") == 5, rows
"'
check "wide multi-column output stays within the pane width" 'printf "%s" "$MULTI_WIDE" | python3 -c "
import re, sys, unicodedata
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
for line in sys.stdin.read().splitlines():
    w = sum(2 if unicodedata.east_asian_width(c) in (\"W\", \"F\") else 1 for c in ansi.sub(\"\", line))
    assert w <= 300, (w, line)
"'
MULTI_CAP="$(printf '%s' "$MULTI_SAMPLE" | CLAUDE_HISTORY_WIDTH=500 python3 "$SCRIPTS/statusline.py")"
check "more width does not add columns past five" 'printf "%s" "$MULTI_CAP" | python3 -c "
import re, sys
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
row = [ansi.sub(\"\", l) for l in sys.stdin.read().splitlines() if \"multi entry 19\" in l]
assert row and row[0].count(\"❯\") == 5, row
"'

# Entries that render empty do not reserve empty columns.
FILTERED="$WORK/filtered"
mkdir -p "$FILTERED"
python3 - "$CONFIG/history.jsonl" "$FILTERED" <<'PY2'
import json
import sys
import time

path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
with open(path, "a", encoding="utf-8") as fh:
    for i in range(20):
        if i < 16:
            display, pastes = "[Pasted text #1 +1 lines]", {"1": {"content": "body"}}
        else:
            display, pastes = "visible entry %d" % i, {}
        fh.write(json.dumps({
            "display": display, "project": proj, "sessionId": "filtered",
            "timestamp": now - (19 - i) * 60000, "pastedContents": pastes,
        }) + "\n")
PY2
FILTERED_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1]}}))' "$FILTERED")"
FILTERED_OUT="$(printf '%s' "$FILTERED_SAMPLE" | CLAUDE_HISTORY_WIDTH=300 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "filtered entries do not reserve empty columns" 'printf "%s" "$FILTERED_OUT" | python3 -c "
import sys
rows = sys.stdin.read().splitlines()
assert any(\"visible entry 19\" in r for r in rows), rows
# Four visible entries over three rows need two columns; five would start near x=56.
assert all(r.find(\"❯\") >= 150 for r in rows if \"❯\" in r), rows
"'

# Paste preview is opt-in.
PLAIN_OUT="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=260 python3 "$SCRIPTS/statusline.py")"
check "paste preview is off by default" 'printf "%s" "$PLAIN_OUT" | grep -q "\[paste\]" && ! printf "%s" "$PLAIN_OUT" | grep -q "secret first line"'
PASTED_OUT="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=260 CLAUDE_HISTORY_PASTE=1 python3 "$SCRIPTS/statusline.py")"
check "paste preview shows the first line when enabled" 'printf "%s" "$PASTED_OUT" | grep -q "secret first line"'

# A transcript pasted from a shell opens with the prompt line; the prompt says
# nothing about intent, so the preview is the command after it.
check "a shell-prompt first line is stripped from the preview" 'printf "%s" "$PASTED_OUT" | grep -q "make install deploy the box" && ! printf "%s" "$PASTED_OUT" | grep -q "itdev@host ssl"'

# A cache file with invalid UTF-8 must not take the whole column down.
check "a non-UTF-8 paste cache does not break the bar" 'printf "%s" "$PASTED_OUT" | grep -q "binary paste"'

# A transcript pasted inline keeps the prompt line; the command is what matters.
check "a leading shell prompt is stripped from the display" 'printf "%s" "$PASTED_OUT" | grep -q "systemctl restart nginx" && ! printf "%s" "$PASTED_OUT" | grep -q "\[root@host"'
check "a starship prompt prefix is stripped inline" 'printf "%s" "$PASTED_OUT" | grep -q "cargo test" && ! printf "%s" "$PASTED_OUT" | grep -q "~/proj on"'
check "weak prompt-like text keeps its subject" 'printf "%s" "$PASTED_OUT" | grep -q "CPU% is high"'

# Prompt shapes: environment prefixes, Starship module lines, PowerShell and
# cmd, zsh's default `hostname%`. Bare `#`/`>`, prose arrows, host-like prose,
# and prose that merely quotes a glyph must stay text.
SHAPES="$(python3 - "$SCRIPTS/history_bar.py" <<'PY'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("hb", sys.argv[1])
hb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hb)


def preview_hit(text):
    return hb.paste_first_line({"content": text}) != hb.clean(text)


def strip_hit(text):
    return hb.prompt_prefix_end(hb.clean(text)) > 0


preview_prompts = [
    "[itdev@host ssl]$ knt",
    "[root@host ~]# systemctl restart nginx",
    "itdev@host:~$ ls",
    "(base) itdev@host:~$ ls",
    "(venv) $ ls",
    "admin@host ~ $ ls",
    "$ ls",
    "macbook% ls",
    "PS> ls",
    "PS C:\\Users\\me> dir",
    "C:\\Users\\me>dir",
    "~/proj on  main \u276f ls",
    "~/proj on  main [!?] \u276f ls",
]
strip_prompts = [
    "[itdev@host ssl]$ knt",
    "[root@host ~]# systemctl restart nginx",
    "itdev@host:~$ ls",
    "(base) itdev@host:~$ ls",
    "(venv) $ ls",
    "admin@host ~ $ ls",
    "PS> ls",
    "PS C:\\Users\\me> dir",
    "C:\\Users\\me>dir",
    "~/proj on  main \u276f ls",
    "~/proj on  main [!?] \u276f ls",
]
others = [
    "100% done",
    "# Run a command through the SOCKS5 proxy",
    "> quoted line",
    "A \u2192 B",
    "user@host is down",
]
weak = ["$ ls", "macbook% ls", "\u03bb calculus"]
# A typed sentence can quote a prompt, glyph included; it keeps its head.
prose = [
    "\u9694\u58c1 \u72b6\u6001\u680f\u8fd8\u663e\u793a\u7740 \u201c\u276f \u00bb [itdev@host ssl]$ knt\u201c \u8fd9\u6837\u513f\u7684\u547d\u4ee4",
    "the bar shows \u276f commands",
]
bad = (
    [t for t in preview_prompts if not preview_hit(t)]
    + [t for t in strip_prompts if not strip_hit(t)]
    + [t for t in others if preview_hit(t)]
    + [t for t in weak if not preview_hit(t) or strip_hit(t)]
    + [t for t in prose if preview_hit(t) or strip_hit(t)]
)
# Exact previews: the command after the prompt; a prompt-only line is skipped.
exact = [
    ("[itdev@host ssl]$ make install\ninstalled", "make install"),
    ("~/proj on  main \u276f\ncargo test", "cargo test"),
    ("[root@host ~]#\n\nls -l", "ls -l"),
    ("[root@host ~]#", ""),
    ("plain first line\nsecond", "plain first line"),
]
bad += [t for t, want in exact if hb.paste_first_line({"content": t}) != want]
print("ok" if not bad else repr(bad))
PY
)"
check "prompt shapes are recognised without over-matching" '[ "$SHAPES" = "ok" ]'

STRAY="$(python3 - "$SCRIPTS" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import history_bar as hb
junk = ["`", "1", "12", "..", " ` "]
real = ["y", "ok", "是", "好", "/x", "/ls", "go on", "123",
        "git push the fix", "ls shows nothing, why", "On branch names: use dashes",
        "total 5 items to review", "git status shows a conflict, help"]
junk += ["ls", "pwd", "cd", "clear", "git diff", "git status -s", "git log --oneline",
         "git push", "ls -la",
         "On branch main Your branch is up to date",
         "Untracked files: (use \"git add <file>...\" to include in what will be committed)",
         "Changes not staged for commit: modified: a.py",
         "total 48 drwxr-xr-x 2 a staff 64 Nov 1 x",
         "-rw-r--r--@ 1 a staff 2.9K Nov 20 x"]
bad = [t for t in junk if not hb.is_noise(t)] + [t for t in real if hb.is_noise(t)]
print("ok" if not bad else repr(bad))
PY
)"
check "stray characters, bare shell commands and pasted git status / ls -l output are noise" '[ "$STRAY" = "ok" ]'

# An input that is only a paste takes a slot only as the preview line; image-only
# inputs are skipped
# and image placeholders are stripped from entries that also have text.
check "image-only inputs are skipped" '! printf "%s" "$PASTED_OUT" | grep -q "Image #"'
check "text next to a paste still shows" 'printf "%s" "$PASTED_OUT" | grep -q "why does this fail"'
check "image placeholder is dropped, text stays" 'printf "%s" "$PASTED_OUT" | grep -q "check the layout"'

# No matching history: left column only.
NOHIST="$WORK/nohistory"
mkdir -p "$NOHIST"
NOHIST_SAMPLE="$(python3 - "$NOHIST" <<'PY'
import json
import sys
print(json.dumps({
    "model": {"display_name": "Claude"},
    "workspace": {"current_dir": sys.argv[1]},
    "context_window": {"total_input_tokens": 42000, "context_window_size": 200000},
    "effort": {"level": "high"},
}))
PY
)"
EMPTY_OUT="$(printf '%s' "$NOHIST_SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py")"
check "no history still prints the four left rows" '[ "$(printf "%s\n" "$EMPTY_OUT" | wc -l | tr -d " ")" = "4" ] && printf "%s" "$EMPTY_OUT" | grep -q "effort:high" && ! printf "%s" "$EMPTY_OUT" | grep -q "❯"'

# Parent fallback stops at the git root. A container directory without .git
# (like ~/Codes) must not lend its old prompts to a new project beneath it.
CONT="$WORK/container"
REPO="$WORK/repo"
mkdir -p "$CONT/newproj" "$REPO/.git" "$REPO/sub/deep"
python3 - "$CONFIG/history.jsonl" "$CONT" "$REPO" <<'PY'
import json
import sys
import time

path, cont, repo = sys.argv[1:4]
now = int(time.time() * 1000)
with open(path, "a", encoding="utf-8") as fh:
    for project, display in ((cont, "container old prompt"), (repo, "repo root prompt")):
        fh.write(json.dumps({"display": display, "project": project, "sessionId": "t",
                             "timestamp": now, "pastedContents": {}}) + "\n")
PY
CONT_OUT="$(python3 "$SCRIPTS/history_bar.py" "$CONT/newproj" 3)"
check "no-git parent does not leak into a new project" '! printf "%s" "$CONT_OUT" | grep -q "container old prompt"'
CONT_SELF="$(python3 "$SCRIPTS/history_bar.py" "$CONT" 3)"
check "no-git directory still shows its own history" 'printf "%s" "$CONT_SELF" | grep -q "container old prompt"'
REPO_OUT="$(python3 "$SCRIPTS/history_bar.py" "$REPO/sub/deep" 3)"
check "git subdirectory still falls back to the repo root" 'printf "%s" "$REPO_OUT" | grep -q "repo root prompt"'

# Two sessions in one directory: CLAUDE_HISTORY_SCOPE=session keeps them apart.
SESS="$WORK/sessproj"
mkdir -p "$SESS"
python3 - "$CONFIG/history.jsonl" "$SESS" <<'PY'
import json
import sys
import time

path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
with open(path, "a", encoding="utf-8") as fh:
    for i, (sid, display) in enumerate((("sA", "task alpha one"), ("sB", "task beta one"),
                                        ("sA", "task alpha two"), ("sB", "task beta two"))):
        fh.write(json.dumps({"display": display, "project": proj, "sessionId": sid,
                             "timestamp": now + i, "pastedContents": {}}) + "\n")
PY
sess_run() {  # $1 = session id, rest = env assignments
  sid="$1"; shift
  printf '{"session_id":"%s","workspace":{"current_dir":"%s"},"model":{"display_name":"Claude"}}' "$sid" "$SESS" \
    | env CLAUDE_HISTORY_WIDTH=140 "$@" python3 "$SCRIPTS/statusline.py"
}
SESS_ALL="$(sess_run sA)"
SESS_A="$(sess_run sA CLAUDE_HISTORY_SCOPE=session)"
SESS_B="$(sess_run sB CLAUDE_HISTORY_SCOPE=session)"
check "default scope shows every session in the directory" 'printf "%s" "$SESS_ALL" | grep -q "task alpha two" && printf "%s" "$SESS_ALL" | grep -q "task beta two"'
check "session scope shows only the current session" 'printf "%s" "$SESS_A" | grep -q "task alpha two" && ! printf "%s" "$SESS_A" | grep -q "task beta"'
check "session scope isolates the other session too" 'printf "%s" "$SESS_B" | grep -q "task beta two" && ! printf "%s" "$SESS_B" | grep -q "task alpha"'

# A prompt resent after a dropped connection shows once, at its newest time.
DUP="$WORK/dupproj"
mkdir -p "$DUP"
python3 - "$CONFIG/history.jsonl" "$DUP" <<'PY'
import json
import sys
import time

path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
rows = [("far apart", {}), ("middle prompt", {}), ("far apart", {}),
        ("retry me please", {}), ("retry me please", {}),
        ("[Pasted text #1 +2 lines] go", {"1": {"id": 1, "type": "text", "content": "body A"}}),
        ("[Pasted text #1 +2 lines] go", {"1": {"id": 1, "type": "text", "content": "body B"}})]
with open(path, "a", encoding="utf-8") as fh:
    for i, (display, pastes) in enumerate(rows):
        fh.write(json.dumps({"display": display, "project": proj, "sessionId": "d1",
                             "timestamp": now + i, "pastedContents": pastes}) + "\n")
PY
DUP_OUT="$(python3 "$SCRIPTS/history_bar.py" "$DUP" 10)"
check "an adjacent repeat shows once" '[ "$(printf "%s" "$DUP_OUT" | grep -o "retry me please" | wc -l | tr -d " ")" = "1" ]'
check "a repeat separated by another input is kept" '[ "$(printf "%s" "$DUP_OUT" | grep -o "far apart" | wc -l | tr -d " ")" = "2" ]'
check "same placeholder with different paste content is kept" '[ "$(printf "%s" "$DUP_OUT" | grep -o "\[paste\] go" | wc -l | tr -d " ")" = "2" ]'

# An input that is only a paste is skipped by default; with the preview on it
# shows its first line, or the command after the prompt for a shell transcript.
PO="$WORK/pasteonly"
mkdir -p "$PO"
python3 - "$CONFIG/history.jsonl" "$PO" "$PROMPT_HASH" <<'PY'
import json
import sys
import time

path, proj, prompt_digest = sys.argv[1:4]
now = int(time.time() * 1000)
rows = [("[Pasted text #1 +2 lines]", {"1": {"id": 1, "type": "text", "content": "only paste body\nsecond"}}),
        ("[Pasted text #2 +2 lines]", {"2": {"contentHash": prompt_digest}}),
        ("[Image #3]", {})]
with open(path, "a", encoding="utf-8") as fh:
    for i, (display, pastes) in enumerate(rows):
        fh.write(json.dumps({"display": display, "project": proj, "sessionId": "po",
                             "timestamp": now + i, "pastedContents": pastes}) + "\n")
PY
PO_OFF="$(python3 "$SCRIPTS/history_bar.py" "$PO" 10)"
PO_ON="$(CLAUDE_HISTORY_PASTE=1 python3 "$SCRIPTS/history_bar.py" "$PO" 10)"
check "paste-only inputs are skipped by default" '! printf "%s" "$PO_OFF" | grep -q "\[paste\]" && ! printf "%s" "$PO_OFF" | grep -q "only paste body"'
check "paste-only input shows its first line with the preview" 'printf "%s" "$PO_ON" | grep -q "only paste body"'
check "paste-only shell transcript shows its command, not [paste]" '! printf "%s" "$PO_ON" | grep -q "\[paste\]" && printf "%s" "$PO_ON" | grep -q "make install" && ! printf "%s" "$PO_ON" | grep -q "itdev@host ssl"'
check "image-only input stays skipped" '! printf "%s" "$PO_OFF" | grep -q "Image"'

# With the preview on, a paste shows the first line of the agent's reply from the
# session transcript (paired by time); without a reply it falls back to the
# command in the paste.
SM="$WORK/summary"
SID="sum-session-0001"
mkdir -p "$SM" "$CONFIG/projects/sum"
python3 - "$CONFIG" "$SM" "$SID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


paste = lambda body: {"1": {"id": 1, "type": "text", "content": body}}
rows = [
    (now - 3000, "[Pasted text #1 +2 lines]", paste("[itdev@host ~]$ nginx -t\nok"), "**结论：配置没问题**\n\n细节"),
    (now - 2000, "[Pasted text #1 +2 lines]", paste("[itdev@host ~]$ unanswered cmd\nok"), None),
    (now - 1000, "typed words [Pasted text #1 +2 lines]", paste("[itdev@host ~]$ other cmd\nok"), "- 第三条回复"),
]
with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, display, pastes, _ in rows:
        fh.write(json.dumps({"display": display, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": pastes}, ensure_ascii=False) + "\n")
with open(config + "/projects/sum/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    for ts, display, _, reply in rows:
        fh.write(json.dumps({"type": "user", "promptSource": "typed", "sessionId": sid,
                             "timestamp": iso(ts + 300), "message": {"content": display}}) + "\n")
        fh.write(json.dumps({"type": "assistant", "sessionId": sid, "timestamp": iso(ts + 900),
                             "message": {"content": [{"type": "thinking", "thinking": "x"}]}}) + "\n")
        if reply:
            fh.write(json.dumps({"type": "assistant", "sessionId": sid, "timestamp": iso(ts + 1000),
                                 "message": {"content": [{"type": "text", "text": reply}]}}, ensure_ascii=False) + "\n")
            fh.write(json.dumps({"type": "user", "sessionId": sid, "timestamp": iso(ts + 1100),
                                 "message": {"content": [{"type": "tool_result"}]}}) + "\n")
PY
SM_ON="$(CLAUDE_HISTORY_PASTE=1 python3 "$SCRIPTS/history_bar.py" "$SM" 10)"
SM_OFF="$(python3 "$SCRIPTS/history_bar.py" "$SM" 10)"
check "paste shows the agent's reply line, markup removed" 'printf "%s" "$SM_ON" | grep -q "» 结论：配置没问题" && ! printf "%s" "$SM_ON" | grep -q "\*\*"'
check "only the first reply line is used" '! printf "%s" "$SM_ON" | grep -q "细节"'
check "a paste without a reply falls back to its command" 'printf "%s" "$SM_ON" | grep -q "» unanswered cmd"'
check "typed text stays before the reply preview" 'printf "%s" "$SM_ON" | grep -q "typed words » 第三条回复"'
check "reply lines are not read with the preview off" '! printf "%s" "$SM_OFF" | grep -q "结论"'


# Choice-box (AskUserQuestion) answers are not in history.jsonl; they come from
# the session transcript, merged by time and marked with "↳".
CH="$WORK/choices"
CSID="choice-session-0001"
mkdir -p "$CH" "$CONFIG/projects/choice"
python3 - "$CONFIG" "$CH" "$CSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def result(ms, answers, **extra):
    rec = {"type": "user", "sessionId": sid, "timestamp": iso(ms),
           "message": {"content": [{"type": "tool_result"}]},
           "toolUseResult": {"questions": [], "answers": answers}}
    rec.update(extra)
    return rec


with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, text in ((now - 5000, "before the question"), (now - 1000, "after the answer")):
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": {}}) + "\n")
with open(config + "/projects/choice/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps(result(now - 9000, {"q0": "too old answer"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(result(now - 3000, {"应用全部？": "全部应用（推荐）", "Should we also rewrite the whole module?": "先不改"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps({"type": "user", "sessionId": sid, "timestamp": iso(now - 2500),
                         "message": {"content": [{"type": "tool_result", "is_error": True}]},
                         "toolUseResult": "Error: rejected"}) + "\n")
    fh.write(json.dumps(result(now - 2000, {"q3": "sidechain answer"}, isSidechain=True)) + "\n")
PY
CH_ON="$(python3 "$SCRIPTS/history_bar.py" "$CH" 2)"
CH_ALL="$(python3 "$SCRIPTS/history_bar.py" "$CH" 10)"
CH_OFF="$(CLAUDE_HISTORY_CHOICES=0 python3 "$SCRIPTS/history_bar.py" "$CH" 10)"
check "a choice-box shows question → answer, joined across questions, without the recommended tag" 'printf "%s" "$CH_ALL" | grep -q "↳ 应用全部 → 全部应用 / "'
check "a long question is cut so the answer stays" 'printf "%s" "$CH_ALL" | grep -q "Should we also … → 先不改"'
check "choice answers sit between prompts by time" 'printf "%s" "$CH_ALL" | grep -q "after the answer.*↳ .* → 全部应用.*before the question"'
check "a rejected question and a sidechain answer are not shown" '! printf "%s" "$CH_ALL" | grep -q "sidechain answer\|rejected"'
check "choice answers count toward the entry limit" '! printf "%s" "$CH_ON" | grep -q "before the question" && printf "%s" "$CH_ON" | grep -q "→ 全部应用"'
check "CLAUDE_HISTORY_CHOICES=0 hides choice answers" '! printf "%s" "$CH_OFF" | grep -q "↳"'

# Cross-session messages from another Claude Code session (kind "peer",
# <cross-session-message>) are absent from history.jsonl; they come from the
# session transcript, merged by time and marked "⇄". Subagent hand-backs
# (<agent-message>) are not shown.
PR="$WORK/peers"
PSID="peer-session-0001"
mkdir -p "$PR" "$CONFIG/projects/peer"
python3 - "$CONFIG" "$PR" "$PSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def user(ms, content, **extra):
    rec = {"type": "user", "sessionId": sid, "timestamp": iso(ms),
           "isMeta": True, "promptSource": "system",
           "message": {"content": content}}
    rec.update(extra)
    return rec


with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, text in ((now - 5000, "before the peer message"), (now - 1000, "after the peer message")):
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": {}}) + "\n")
with open(config + "/projects/peer/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps(user(
        now - 3000,
        'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/x.sock" from-name="other-tab" from-mode="prompting">\ntag body\n</cross-session-message>',
        origin={"kind": "peer", "name": "other-tab", "fromMode": "prompting",
                "body": "Relay the user request\nsecond line"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 4000,
        'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/y.sock" from-name="tag-only">\nfallback body line\n</cross-session-message>'),
        ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 2500,
        'Another Claude session sent a message:\n<agent-message from="agent-1">\nsubagent report line\n</agent-message>',
        origin={"kind": "peer", "name": "general-purpose",
                "body": "subagent report line"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 2200,
        'Another Claude session sent a message:\n<agent-message from="agent-2">\nagent prompting line\n</agent-message>',
        origin={"kind": "peer", "name": "agent-x", "fromMode": "prompting",
                "body": "agent prompting line"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 1800,
        'please explain <cross-session-message from-name="fake">typed tag line</cross-session-message>',
        promptSource="typed",
        origin={"kind": "human"}), ensure_ascii=False) + "\n")
PY
PR_ON="$(python3 "$SCRIPTS/history_bar.py" "$PR" 10)"
PR_OFF="$(CLAUDE_HISTORY_PEERS=0 python3 "$SCRIPTS/history_bar.py" "$PR" 10)"
PR_ONLY="$(python3 "$SCRIPTS/history_bar.py" "$PR" 2)"
check "a cross-session message shows sender and first body line, marked ⇄" 'printf "%s" "$PR_ON" | grep -q "⇄ @other-tab: Relay the user request" && ! printf "%s" "$PR_ON" | grep -q "second line"'
check "a cross-session message falls back to the <cross-session-message> block" 'printf "%s" "$PR_ON" | grep -q "⇄ @tag-only: fallback body line"'
check "a subagent hand-back is not shown" '! printf "%s" "$PR_ON" | grep -q "subagent report line\|agent prompting line"'
check "a typed prompt quoting the message tag is not shown as a peer message" '! printf "%s" "$PR_ON" | grep -q "⇄ @fake"'
check "cross-session messages sit between prompts by time" 'printf "%s" "$PR_ON" | grep -q "after the peer message.*⇄ @other-tab.*before the peer message"'
check "cross-session messages count toward the entry limit" 'printf "%s" "$PR_ONLY" | grep -q "⇄ @other-tab" && ! printf "%s" "$PR_ONLY" | grep -q "fallback body line" && ! printf "%s" "$PR_ONLY" | grep -q "before the peer message"'
check "CLAUDE_HISTORY_PEERS=0 hides cross-session messages" '! printf "%s" "$PR_OFF" | grep -q "⇄"'
PR_FULL="$(python3 "$SCRIPTS/history_bar.py" --full "$PR" 20 --session "$PSID")"
check "--full lists cross-session messages in the session group" 'printf "%s" "$PR_FULL" | grep -q "⇄ @other-tab"'

# A session that has not typed any prompt yet still shows the message another
# session sent to it, with session scope.
FP="$WORK/peers-fresh"
FSID="fresh-session-0001"
mkdir -p "$FP" "$CONFIG/projects/fresh"
python3 - "$CONFIG" "$FSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, sid = sys.argv[1:3]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


with open(config + "/projects/fresh/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps({
        "type": "user", "sessionId": sid, "timestamp": iso(now - 1000),
        "isMeta": True, "promptSource": "system",
        "message": {"content": 'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/z.sock" from-name="other-tab" from-mode="prompting">\nhello from the other tab\n</cross-session-message>'},
        "origin": {"kind": "peer", "name": "other-tab", "fromMode": "prompting",
                   "body": "hello from the other tab"}}, ensure_ascii=False) + "\n")
PY
FRESH_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1]},"session_id":sys.argv[2]}))' "$FP" "$FSID")"
FRESH_OUT="$(printf '%s' "$FRESH_SAMPLE" | CLAUDE_HISTORY_SCOPE=session CLAUDE_HISTORY_WIDTH=140 python3 "$SCRIPTS/statusline.py")"
check "a session with no typed prompts still shows its cross-session message" 'printf "%s" "$FRESH_OUT" | grep -q "⇄ @other-tab: hello from the other tab"'

# A cross-session message early in a long transcript stays visible past the
# 4 MiB window used for choices and cancels.
PB="$WORK/peers-big"
BSID="big-session-0001"
mkdir -p "$PB" "$CONFIG/projects/big"
python3 - "$CONFIG" "$PB" "$BSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    fh.write(json.dumps({"display": "after the big transcript", "project": proj, "sessionId": sid,
                         "timestamp": now - 1000, "pastedContents": {}}) + "\n")
with open(config + "/projects/big/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps({
        "type": "user", "sessionId": sid, "timestamp": iso(now - 600000),
        "isMeta": True, "promptSource": "system",
        "message": {"content": 'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/b.sock" from-name="old-tab" from-mode="prompting">\nearly message\n</cross-session-message>'},
        "origin": {"kind": "peer", "name": "old-tab", "fromMode": "prompting",
                   "body": "early message"}}, ensure_ascii=False) + "\n")
    filler = "x" * 9000
    for _ in range(500):
        fh.write(json.dumps({"type": "assistant", "sessionId": sid, "timestamp": iso(now - 500000),
                             "message": {"content": [{"type": "text", "text": filler}]}}) + "\n")
PY
PB_OUT="$(python3 "$SCRIPTS/history_bar.py" "$PB" 10)"
check "a cross-session message early in a >4 MiB transcript is still found" 'printf "%s" "$PB_OUT" | grep -q "⇄ @old-tab: early message"'

python3 - "$CONFIG" "$BSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, sid = sys.argv[1:3]
ms = int(time.time() * 1000) - 400000
stamp = datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")
with open(config + "/projects/big/" + sid + ".jsonl", "a", encoding="utf-8") as fh:
    fh.write(json.dumps({
        "type": "user", "sessionId": sid, "timestamp": stamp,
        "isMeta": True, "promptSource": "system",
        "message": {"content": 'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/c.sock" from-name="new-tab" from-mode="prompting">\nlate message\n</cross-session-message>'},
        "origin": {"kind": "peer", "name": "new-tab", "fromMode": "prompting",
                   "body": "late message"}}, ensure_ascii=False) + "\n")
PY
PB_APPEND="$(python3 "$SCRIPTS/history_bar.py" "$PB" 10)"
check "a message appended after a cached scan is found" 'printf "%s" "$PB_APPEND" | grep -q "⇄ @new-tab: late message"'

# A prompt cancelled with Esc before the agent wrote text or called a tool is
# dropped; an interrupt after any agent work, or a rejected tool call, is not.
CX="$WORK/cancelled"
XSID="cancel-session-0001"
mkdir -p "$CX" "$CONFIG/projects/cancel"
python3 - "$CONFIG" "$CX" "$XSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def user(ms, text, **extra):
    rec = {"type": "user", "sessionId": sid, "timestamp": iso(ms),
           "message": {"content": [{"type": "text", "text": text}]}}
    rec.update(extra)
    return rec


def agent(ms, block):
    return {"type": "assistant", "sessionId": sid, "timestamp": iso(ms),
            "message": {"content": [block]}}


prompts = [(now - 80000, "cancelled at once"), (now - 60000, "cancelled after tool"),
           (now - 40000, "tool rejected"), (now - 20000, "answered normally")]
with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, text in prompts:
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": {}}) + "\n")
recs = []
for ts, text in prompts:
    recs.append(user(ts + 300, text, promptSource="typed"))
    if text == "cancelled at once":
        recs.append(agent(ts + 900, {"type": "thinking", "thinking": "..."}))
        recs.append(user(ts + 2000, "[Request interrupted by user]"))
    elif text == "cancelled after tool":
        recs.append(agent(ts + 900, {"type": "tool_use", "id": "t1", "name": "Bash", "input": {}}))
        recs.append(user(ts + 2000, "[Request interrupted by user]"))
    elif text == "tool rejected":
        recs.append(agent(ts + 900, {"type": "text", "text": "running it"}))
        recs.append(user(ts + 2000, "[Request interrupted by user for tool use]"))
    else:
        recs.append(agent(ts + 900, {"type": "text", "text": "done"}))
with open(config + "/projects/cancel/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    for rec in recs:
        fh.write(json.dumps(rec) + "\n")
PY
CX_ON="$(python3 "$SCRIPTS/history_bar.py" "$CX" 10)"
CX_OFF="$(CLAUDE_HISTORY_CANCELLED=0 python3 "$SCRIPTS/history_bar.py" "$CX" 10)"
check "a prompt cancelled before any agent work is dropped" '! printf "%s" "$CX_ON" | grep -q "cancelled at once"'
check "a prompt interrupted after a tool call stays" 'printf "%s" "$CX_ON" | grep -q "cancelled after tool"'
check "a rejected tool call does not drop its prompt" 'printf "%s" "$CX_ON" | grep -q "tool rejected"'
check "an answered prompt stays" 'printf "%s" "$CX_ON" | grep -q "answered normally"'
check "CLAUDE_HISTORY_CANCELLED=0 keeps cancelled prompts" 'printf "%s" "$CX_OFF" | grep -q "cancelled at once"'


# A long prompt wraps onto spare rows of the column and is cut with "…" only
# when the rows run out; the age stays at the end of the last line.
WRAP="$(python3 - "$SCRIPTS/history_bar.py" <<'PY'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("hb", sys.argv[1])
hb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hb)

long_text = "word " * 30 + "end"
roomy = hb.column_lines([(long_text, "1m")], 5, 40)
assert 1 < len(roomy) <= 5, roomy
assert "…" not in "".join(roomy) and roomy[-1].endswith(" · 1m"), roomy
assert roomy[0].startswith("❯ ") and all(l.startswith("  ") for l in roomy[1:]), roomy
assert all(hb.text_width(l) <= 40 for l in roomy), roomy
tight = hb.column_lines([(long_text, "1m")], 2, 40)
assert len(tight) == 2 and "…" in tight[-1] and tight[-1].endswith(" · 1m"), tight
cjk = hb.column_lines([("中" * 100, "now")], 3, 30)
assert len(cjk) == 3 and all(hb.text_width(l) <= 30 for l in cjk), cjk
# Spare rows go to the newest entry; older ones keep one line each.
mix = hb.column_lines([("older " * 20, "2m"), (long_text, "1m")], 4, 40)
assert len(mix) == 4 and mix[0].startswith("❯ older") and mix[1].startswith("❯ word"), mix
# A full column keeps one line per entry.
full = hb.column_lines([(long_text, "3m"), (long_text, "2m"), (long_text, "1m")], 3, 40)
assert len(full) == 3 and all(l.startswith("❯ ") for l in full), full
print("ok")
PY
)"
check "long prompts wrap on spare rows and are cut with … only when rows run out" '[ "$WRAP" = "ok" ]'

# Dropping `[Image #N]` also drops the separators and invisible characters it
# leaves at the front; a lone separator after an image carries no intent.
IMG="$WORK/imgproj"
mkdir -p "$IMG"
python3 - "$CONFIG/history.jsonl" "$IMG" <<'PY'
import json
import sys
import time

path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
rows = ["[Image #1] ，有时候因为网络中断", "[Image #2] \u200b。 only after image",
        "[Image #3] ，", "?lead stays", "[Image #4] /resume now"]
with open(path, "a", encoding="utf-8") as fh:
    for i, display in enumerate(rows):
        fh.write(json.dumps({"display": display, "project": proj, "sessionId": "i1",
                             "timestamp": now + i, "pastedContents": {}}) + "\n")
PY
IMG_OUT="$(python3 "$SCRIPTS/history_bar.py" "$IMG" 10)"
check "separators after a dropped image placeholder are trimmed" 'printf "%s" "$IMG_OUT" | grep -q "❯ 有时候因为网络中断" && printf "%s" "$IMG_OUT" | grep -q "❯ only after image"'
check "an image followed only by punctuation is skipped" '[ "$(printf "%s" "$IMG_OUT" | grep -o "❯" | wc -l | tr -d " ")" = "4" ]'
check "punctuation is kept when no placeholder was dropped" 'printf "%s" "$IMG_OUT" | grep -q "❯ ?lead stays"'
check "a slash after an image is kept" 'printf "%s" "$IMG_OUT" | grep -q "❯ /resume now"'

# --- install / uninstall ------------------------------------------------------
cat > "$CONFIG/settings.json" <<'JSON'
{
  "model": "sonnet",
  "permissions": {
    "allow": ["Bash(ls:*)"]
  }
}
JSON
BEFORE="$(shasum "$CONFIG/settings.json" | awk '{print $1}')"
bash "$SCRIPTS/install.sh" --dry-run --lang zh >/dev/null
check "dry-run does not change settings" '[ "$(shasum "$CONFIG/settings.json" | awk "{print \$1}")" = "$BEFORE" ]'

check "--session adds the scope flag" 'bash "$SCRIPTS/install.sh" --dry-run --session | grep -q "CLAUDE_HISTORY_SCOPE=session"'
bash "$SCRIPTS/install.sh" --lang zh --paste >/dev/null
check "install sets statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
c=d[\"statusLine\"][\"command\"]
assert \"CLAUDE_HISTORY_LANG=zh\" in c and \"CLAUDE_HISTORY_PASTE=1\" in c
assert \"prompt-history-bar/statusline.py\" in c
" "$CONFIG/settings.json"'
check "install keeps other settings" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d[\"model\"]==\"sonnet\"
assert d[\"permissions\"][\"allow\"]==[\"Bash(ls:*)\"]
" "$CONFIG/settings.json"'
check "install creates a backup" 'ls "$CONFIG"/settings.json.bak.* >/dev/null 2>&1'
check "install copies the runtime" '[ -f "$CONFIG/statusline/prompt-history-bar/statusline.py" ] && [ -f "$CONFIG/statusline/prompt-history-bar/entries.py" ] && [ -f "$CONFIG/statusline/prompt-history-bar/transcript.py" ]'
INSTALLED_OUT="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$CONFIG/statusline/prompt-history-bar/statusline.py")"
check "installed runtime renders history" 'printf "%s" "$INSTALLED_OUT" | grep -q "newest prompt"'

AFTER="$(shasum "$CONFIG/settings.json" | awk '{print $1}')"
bash "$SCRIPTS/install.sh" --lang zh --paste >/dev/null
check "reinstall is a no-op" '[ "$(shasum "$CONFIG/settings.json" | awk "{print \$1}")" = "$AFTER" ]'

# --refresh writes refreshInterval next to the command.
check "--refresh shows in dry-run" 'bash "$SCRIPTS/install.sh" --dry-run --lang zh --paste --refresh 10 | grep -q "refreshInterval: 10"'
check "--refresh rejects non-numbers" '! bash "$SCRIPTS/install.sh" --dry-run --refresh abc >/dev/null 2>&1'
check "--refresh rejects 0" '! bash "$SCRIPTS/install.sh" --dry-run --refresh 0 >/dev/null 2>&1'
bash "$SCRIPTS/install.sh" --lang zh --paste --refresh 10 >/dev/null
check "--refresh sets refreshInterval without --force" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d[\"statusLine\"][\"refreshInterval\"]==10
assert \"CLAUDE_HISTORY_LANG=zh\" in d[\"statusLine\"][\"command\"]
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'
AFTER_R="$(shasum "$CONFIG/settings.json" | awk '{print $1}')"
bash "$SCRIPTS/install.sh" --lang zh --paste --refresh 10 >/dev/null
check "reinstall with --refresh is a no-op" '[ "$(shasum "$CONFIG/settings.json" | awk "{print \$1}")" = "$AFTER_R" ]'
bash "$SCRIPTS/install.sh" --lang zh --paste >/dev/null
check "dropping --refresh removes refreshInterval" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"refreshInterval\" not in d[\"statusLine\"]
" "$CONFIG/settings.json"'

# Replacing an existing statusLine (the local migration path).
python3 - "$CONFIG/settings.json" <<'PY'
import json
import sys
p = sys.argv[1]
d = json.load(open(p))
d["statusLine"] = {"type": "command", "command": "bash /old/statusline.sh"}
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False)
PY
bash "$SCRIPTS/install.sh" --lang zh --paste --force >/dev/null
check "force replaces an existing statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"prompt-history-bar/statusline.py\" in d[\"statusLine\"][\"command\"]
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'
if [ "$(grep -c '"statusLine"' "$CONFIG/settings.json")" = "1" ]; then
  ok "force keeps exactly one statusLine key"
else
  no "force keeps exactly one statusLine key"
fi

bash "$CONFIG/statusline/prompt-history-bar/uninstall.sh" --purge >/dev/null
check "uninstall removes statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"statusLine\" not in d
assert d[\"model\"]==\"sonnet\"
assert d[\"permissions\"][\"allow\"]==[\"Bash(ls:*)\"]
" "$CONFIG/settings.json"'
check "uninstall --purge removes the runtime copy" '[ ! -e "$CONFIG/statusline/prompt-history-bar" ]'

# --- installer without the shell wrappers -------------------------------------
# Some distribution channels (ModelScope's npx install among them) drop *.sh
# files, so install.py has to work on its own.
NOSH="$WORK/nosh/scripts"
mkdir -p "$NOSH"
cp "$SCRIPTS"/*.py "$NOSH/"
printf '{"model": "sonnet"}\n' > "$CONFIG/settings.json"
CLAUDE_CONFIG_DIR="$CONFIG" python3 "$NOSH/install.py" --lang zh --paste >/dev/null
check "install.py works without the shell wrappers" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
c=d[\"statusLine\"][\"command\"]
assert \"CLAUDE_HISTORY_LANG=zh\" in c and \"CLAUDE_HISTORY_PASTE=1\" in c
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'
check "install.py copies the runtime" '[ -f "$CONFIG/statusline/prompt-history-bar/install.py" ]'
check "install.py rejects --refresh 0" '! python3 "$NOSH/install.py" --dry-run --refresh 0 >/dev/null 2>&1'
CLAUDE_CONFIG_DIR="$CONFIG" python3 "$CONFIG/statusline/prompt-history-bar/install.py" --uninstall --purge >/dev/null
check "install.py --uninstall --purge from the runtime copy" '[ ! -e "$CONFIG/statusline/prompt-history-bar" ]'
check "install.py --uninstall removes statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"statusLine\" not in d
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'

# A settings directory the installer cannot write (a sandbox, for example):
# exit 5 with a readable message instead of a traceback.
RO="$WORK/readonly"
mkdir -p "$RO"
printf '{"model": "sonnet", "statusLine": {"type": "command", "command": "/x/prompt-history-bar/statusline.py"}}\n' > "$RO/settings.json"
chmod 500 "$RO"
set +e
RO_ERR="$(CLAUDE_CONFIG_DIR="$RO" python3 "$SCRIPTS/install.py" --uninstall 2>&1)"
RO_CODE=$?
set -e
chmod 700 "$RO"
check "a denied settings write exits 5" '[ "$RO_CODE" = 5 ]'
check "a denied settings write prints no traceback" '! printf "%s" "$RO_ERR" | grep -q Traceback'
check "a denied settings write says settings were not modified" 'printf "%s" "$RO_ERR" | grep -q "not modified"'
check "a denied settings write leaves the file alone" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"statusLine\" in d
" "$RO/settings.json"'

# --- /prompt-history: --full ------------------------------------------------
FULL_JSON="$(python3 "$SCRIPTS/history_bar.py" --full "$PROJ")"
fullrows() { python3 -c "import json,sys; print(sum(len(g['rows']) for g in json.load(sys.stdin)))"; }
check "--full prints session groups with newest-first [text, age, tag] rows" 'printf "%s" "$FULL_JSON" | python3 -c "
import json,sys
groups=json.load(sys.stdin)
assert groups[0][\"rows\"][0][0]==\"newest prompt\", groups[0]
assert all(set(g)=={\"session\",\"start\",\"rows\"} and g[\"start\"] for g in groups)
assert all(len(r)==3 for g in groups for r in g[\"rows\"])
assert not any(\"other project prompt\" in r[0] for g in groups for r in g[\"rows\"])
"'
check "--full is not capped to the bar's row count" '[ "$(printf "%s" "$FULL_JSON" | fullrows)" -gt 8 ]'
check "--full honours the limit argument" '[ "$(python3 "$SCRIPTS/history_bar.py" --full "$PROJ" 2 | fullrows)" = "2" ]'
check "--full uses the same labels as the bar (zh)" 'CLAUDE_HISTORY_LANG=zh python3 "$SCRIPTS/history_bar.py" --full "$PROJ" | grep -q "刚刚"'

# Two sessions in one project: groups split by session, newest group first;
# --session keeps only that one.
python3 - "$CONFIG/history.jsonl" "$PROJ" <<'PY'
import json, sys, time
path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
with open(path, "a", encoding="utf-8") as fh:
    for sid, text, back in (("sess-old", "old session first", 9000000), ("sess-old", "old session second", 8900000),
                            ("sess-new", "new session only", 100)):
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": now - back, "pastedContents": {}}) + "\n")
PY
# Inputs the bar hides are listed (tagged) by --full, never in the bar.
python3 - "$CONFIG/history.jsonl" "$PROJ" <<'PY'
import json, sys, time
path, proj = sys.argv[1:3]
now = int(time.time() * 1000)
with open(path, "a", encoding="utf-8") as fh:
    for i, text in enumerate(("!make deploy", "/model opus", "[Image #7]", "[Pasted text #9 +3 lines]", "/prompt-history", "/prompt-history full", "/prompt-history-bar:prompt-history")):
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": "sess-hidden",
                             "timestamp": now - 50 + i, "pastedContents": {}}) + "\n")
PY
HID="$(python3 "$SCRIPTS/history_bar.py" --full "$PROJ" 50 --session sess-hidden)"
check "--full lists bar-hidden inputs with their tag" 'printf "%s" "$HID" | python3 -c "
import json,sys
rows={r[0]:r[2] for g in json.load(sys.stdin) for r in g[\"rows\"]}
assert rows.get(\"!make deploy\")==\"bash\" and rows.get(\"/model opus\")==\"ui\", rows
assert rows.get(\"[image]\")==\"image\" and rows.get(\"[paste]\")==\"paste\", rows
"'
BAR_HID="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=200 python3 "$SCRIPTS/statusline.py")"
check "--full leaves out the plugin's own command" '! printf "%s" "$HID" | grep -q "prompt-history"'
check "the bar still hides those inputs" '! printf "%s" "$BAR_HID" | grep -q "make deploy\|/model opus"'
SPLIT="$(python3 "$SCRIPTS/history_bar.py" --full "$PROJ")"
check "--full splits groups by session, newest first" 'printf "%s" "$SPLIT" | python3 -c "
import json,sys
ids=[g[\"session\"] for g in json.load(sys.stdin)]
assert ids.index(\"sess-new\")<ids.index(\"test\")<ids.index(\"sess-old\") and ids.count(\"sess-old\")==1, ids
"'
check "--full --session lists one session only" 'python3 "$SCRIPTS/history_bar.py" --full "$PROJ" 50 --session sess-old | python3 -c "
import json,sys
g=json.load(sys.stdin)
assert len(g)==1 and g[0][\"session\"]==\"sess-old\" and [r[0] for r in g[0][\"rows\"]]==[\"old session second\",\"old session first\"], g
"'

# --- syntax -------------------------------------------------------------------
check "python files compile" 'python3 -m py_compile "$SCRIPTS/statusline.py" "$SCRIPTS/history_bar.py" "$SCRIPTS/entries.py" "$SCRIPTS/transcript.py" "$SCRIPTS/settings_helper.py" "$SCRIPTS/install.py"'
check "shell files parse" 'bash -n "$SCRIPTS/install.sh" && bash -n "$SCRIPTS/uninstall.sh" && bash -n "$ROOT/tests/run-tests.sh"'

printf '\n%d passed, %d failed (work dir: %s)\n' "$pass" "$fail" "$WORK"
[ "$fail" -eq 0 ]
