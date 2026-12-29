#!/usr/bin/env bash
# --- robustness against malformed JSON field types ---------------------------
ROB="$WORK/robust-config"
mkdir -p "$ROB/projects/p" "$ROB/paste-cache"
ROB_PROJ="$WORK/robust-project"
mkdir -p "$ROB_PROJ"
python3 - "$ROB/history.jsonl" "$ROB/projects/p/sess-robust-1.jsonl" "$ROB_PROJ" <<'PY'
import json, sys, time
hist, transcript, proj = sys.argv[1:4]
now = int(time.time() * 1000)
lines = [
    "not json",
    "[1, 2]",
    json.dumps({"project": [proj], "display": "bad project type"}),
    json.dumps({"project": proj, "display": {"not": "a string"}, "sessionId": "sess-robust-1", "timestamp": now}),
    json.dumps({"project": proj, "display": "ok one", "sessionId": ["not", "hashable"],
                "timestamp": "yesterday", "pastedContents": ["not", "a", "dict"]}),
    '{"project": %s, "display": "inf timestamp", "sessionId": "sess-robust-1", "timestamp": 1e309}' % json.dumps(proj),
    '{"project": %s, "display": "huge timestamp", "sessionId": "sess-robust-1", "timestamp": 1%s}' % (json.dumps(proj), "0" * 400),
    json.dumps({"project": proj, "display": "ok two", "sessionId": "sess-robust-1", "timestamp": now + 1000}),
]
with open(hist, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
tlines = [
    "42",
    '["answers"]',
    json.dumps({"type": "assistant", "sessionId": "sess-robust-1", "timestamp": "2026-12-28T10:00:00Z", "message": "oops"}),
    json.dumps({"type": "assistant", "sessionId": "sess-robust-1", "timestamp": "2026-12-28T10:00:00Z",
                "message": {"content": "plain text"}}),
    json.dumps({"type": "user", "sessionId": "sess-robust-1", "timestamp": "2026-12-28T10:00:00Z",
                "message": {"content": [{"type": "text", "text": "plain"}]}, "toolUseResult": "oops"}),
    json.dumps({"type": "user", "sessionId": "sess-robust-1", "timestamp": "2026-12-28T10:00:00Z",
                "origin": {"kind": "peer", "fromMode": "prompting", "name": "p", "body": "peer body"},
                "message": {"content": "peer text"}}),
    json.dumps({"type": "user", "sessionId": "sess-robust-1", "timestamp": "2026-12-28T10:00:00Z",
                "message": {"content": 'Another session:\n<cross-session-message from-name="x">hi</cross-session-message>'}}),
]
with open(transcript, "w", encoding="utf-8") as fh:
    fh.write("\n".join(tlines) + "\n")
PY
ROB_SAMPLE="$(python3 - "$ROB_PROJ" <<'PY'
import json, sys
print(json.dumps({"model": {"display_name": "Claude"},
                  "workspace": {"current_dir": sys.argv[1]},
                  "session_id": "sess-robust-1"}))
PY
)"
set +e
ROB_BAR="$(printf '%s' "$ROB_SAMPLE" | CLAUDE_CONFIG_DIR="$ROB" CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py" 2>&1)"
ROB_BAR_RC=$?
ROB_FULL="$(CLAUDE_CONFIG_DIR="$ROB" CLAUDE_HISTORY_PASTE=1 python3 "$SCRIPTS/history_bar.py" --full "$ROB_PROJ" 2>&1)"
ROB_FULL_RC=$?
set -e
check "malformed history/transcript types still render the bar" '[ "$ROB_BAR_RC" = 0 ] && printf "%s" "$ROB_BAR" | grep -q "ok two"'
check "malformed history/transcript types do not crash --full" '[ "$ROB_FULL_RC" = 0 ] && printf "%s" "$ROB_FULL" | python3 -c "import json,sys; assert isinstance(json.load(sys.stdin), list)"'
check "malformed bar output has no traceback" '! printf "%s" "$ROB_BAR" | grep -q Traceback'

STATE_TMP="$WORK/state-mode"
mkdir -p "$STATE_TMP"
set +e
MODE_OUT="$(TMPDIR="$STATE_TMP" CLAUDE_CONFIG_DIR="$ROB" python3 - "$SCRIPTS" <<'PY' 2>&1
import os, stat, sys
sys.path.insert(0, sys.argv[1])
os.umask(0o022)
import history_bar, peers
history_bar._remember_width(123)
cpath = peers._peer_cache_path("/tmp/fake.jsonl")
peers._store_peer_cache("/tmp/fake.jsonl", (1, 2, 3), 0, [])
modes = [stat.S_IMODE(os.stat(p).st_mode) for p in (history_bar._cache_path(), cpath)]
print(modes)
PY
)"
MODE_RC=$?
set -e
check "cache files are private (0600)" '[ "$MODE_RC" = 0 ] && printf "%s" "$MODE_OUT" | grep -q "\[384, 384\]"'

CTRL_SAMPLE="$(python3 - <<'PY'
import json
print(json.dumps({
    "model": {"display_name": "Claude\x1b]52;c;x\x07\x9b"},
    "workspace": {"current_dir": "\x1b/tmp\x07"},
    "effort": {"level": "high\x1b\x07"},
    "session_id": "sess\x1b",
}))
PY
)"
CTRL_OUT="$(printf '%s' "$CTRL_SAMPLE" | CLAUDE_CONFIG_DIR="$ROB" CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py" 2>&1)"
check "control characters from stdin fields are stripped" 'printf "%s" "$CTRL_OUT" | python3 -c "
import sys
s = sys.stdin.read()
assert chr(7) not in s and chr(0x9b) not in s and \"\x1b]52\" not in s, repr(s)
assert \"Claude]52;c;x[high]\" in s, repr(s)
"'
