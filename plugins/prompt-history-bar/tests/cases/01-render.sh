#!/usr/bin/env bash
# --- rendering ---------------------------------------------------------------
OUT="$(render)"
check "renders three rows" '[ "$(printf "%s\n" "$OUT" | wc -l | tr -d " ")" = "3" ]'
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

# After cd into a subdirectory, history stays on the launch project directory
# while the left path follows current_dir.
CD_SUB="$HOME_DIR/cd-sub"
mkdir -p "$CD_SUB"
CD_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1],"project_dir":sys.argv[2]}}))' "$CD_SUB" "$PROJ")"
CD_OUT="$(printf '%s' "$CD_SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "history stays on the launch project dir after cd" 'printf "%s" "$CD_OUT" | grep -q "newest prompt"'
check "left path follows current_dir after cd" 'printf "%s" "$CD_OUT" | grep -q "cd-sub" && ! printf "%s" "$CD_OUT" | grep -qF "$PROJ"'

# A git checkout puts the branch on its own row under the path and model shares
# a row with effort, so the left column is four rows.
GIT_DIR_TEST="$WORK/gitbranch"
git init -q "$GIT_DIR_TEST"
git -C "$GIT_DIR_TEST" symbolic-ref HEAD refs/heads/main
git -C "$GIT_DIR_TEST" -c user.name=test -c user.email=test@example.com commit -q --allow-empty -m init
GIT_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1]},"context_window":{"total_input_tokens":42000,"context_window_size":200000},"effort":{"level":"high"}}))' "$GIT_DIR_TEST")"
GIT_OUT="$(printf '%s' "$GIT_SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "branch is on its own row below the path" 'printf "%s\n" "$GIT_OUT" | python3 -c "
import sys
rows = [l.rstrip() for l in sys.stdin.read().splitlines() if l.strip()]
assert rows == [\"$GIT_DIR_TEST\", \"[main]\", \"Claude[high]\", \"compact: 42.0k/200k (21%)\"], rows
"'
EXTRA_OUT="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=100 CLAUDE_STATUSLINE_EXTRA_ROWS=1 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "extra rows extend the history column" 'printf "%s\n" "$EXTRA_OUT" | python3 -c "
import sys
rows = sys.stdin.read().splitlines()
assert len(rows) == 4, rows
assert rows[-1].startswith(\" \") and \"newest prompt\" in rows[-1], rows
"'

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
MULTI_WIDE="$(printf '%s' "$MULTI_SAMPLE" | CLAUDE_HISTORY_WIDTH=360 python3 "$SCRIPTS/statusline.py")"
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
    assert w <= 360, (w, line)
"'
MULTI_CAP="$(printf '%s' "$MULTI_SAMPLE" | CLAUDE_HISTORY_WIDTH=500 python3 "$SCRIPTS/statusline.py")"
check "more width does not add columns past five" 'printf "%s" "$MULTI_CAP" | python3 -c "
import re, sys
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
row = [ansi.sub(\"\", l) for l in sys.stdin.read().splitlines() if \"multi entry 19\" in l]
assert row and row[0].count(\"❯\") == 5, row
"'
MULTI_MID="$(printf '%s' "$MULTI_SAMPLE" | CLAUDE_HISTORY_WIDTH=300 python3 "$SCRIPTS/statusline.py")"
check "a wide pane keeps columns readable instead of squeezing in a fifth" 'printf "%s" "$MULTI_MID" | python3 -c "
import re, sys
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
row = [ansi.sub(\"\", l) for l in sys.stdin.read().splitlines() if \"multi entry 19\" in l]
assert row and row[0].count(\"❯\") == 4, row
"'
MULTI_NARROW="$(printf '%s' "$MULTI_SAMPLE" | CLAUDE_HISTORY_WIDTH=200 python3 "$SCRIPTS/statusline.py")"
check "narrow panes lower the column minimum to fit more columns" 'printf "%s" "$MULTI_NARROW" | python3 -c "
import re, sys
ansi = re.compile(r\"\x1b\[[0-9;]*m\")
row = [ansi.sub(\"\", l) for l in sys.stdin.read().splitlines() if \"multi entry 19\" in l]
assert row and row[0].count(\"❯\") == 3, row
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
