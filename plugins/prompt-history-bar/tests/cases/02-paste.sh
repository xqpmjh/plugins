#!/usr/bin/env bash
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
check "no history still prints the three left rows" '[ "$(printf "%s\n" "$EMPTY_OUT" | wc -l | tr -d " ")" = "3" ] && printf "%s" "$EMPTY_OUT" | grep -q "Claude\[high\]" && ! printf "%s" "$EMPTY_OUT" | grep -q "❯"'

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
