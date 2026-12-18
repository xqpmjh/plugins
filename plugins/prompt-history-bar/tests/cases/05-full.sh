#!/usr/bin/env bash
# --- full history (--full) ---------------------------------------------------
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
    for i, text in enumerate(("!make deploy", "/model opus", "[Image #7]", "[Pasted text #9 +3 lines]", "/prompt-history", "/prompt-history full", "/prompt-history-bar:prompt-history", "/prompt-history-bar:prompt-history-bar", "/prompt-history-bar:prompt-history-bar full")):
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
