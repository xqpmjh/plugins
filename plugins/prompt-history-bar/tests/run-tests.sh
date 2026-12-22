#!/usr/bin/env bash
# Checks for the Prompt History Bar package (requires python3 and git).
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


# --- cases --------------------------------------------------------------------
for case_file in "$ROOT"/tests/cases/*.sh; do
  . "$case_file"
done

printf '\n%d passed, %d failed (work dir: %s)\n' "$pass" "$fail" "$WORK"
[ "$fail" -eq 0 ]
