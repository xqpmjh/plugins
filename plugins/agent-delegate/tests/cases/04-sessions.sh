#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

SUCCESS_JSON="$(fixture qoder-success.json)"
SECOND_JSON="$(fixture qoder-second.json)"

# --- 13. session key reuse ---------------------------------------------------
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-s1" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" -k worker -w "$FIXTURES" -l s1 -- "first task")"
rc=$?
assert_eq "session first rc" "$rc" 0
assert_contains "session first resumed" "$out" '"resumed": false'
assert_contains "session first key" "$out" '"session_key": "worker"'
args="$(cat "$TOP/args-s1")"
print -r -- "$args" | grep -Fxq -- "-r" && bad "session first unexpected resume" || ok
python3 -I - "$TOP/state-sess/sessions/qoder/worker.json" "$TOP/state-sess/sessions/qoder" <<'PY' && ok || bad "session mapping after first run"
import json, os, stat, sys
p, d = sys.argv[1], sys.argv[2]
doc = json.load(open(p, encoding="utf-8"))
assert doc["session_id"] == "sess-1" and doc["runs"] == 1 and doc["agent"] == "qoder"
assert doc["credits_total"] == 0.5
assert stat.S_IMODE(os.stat(p).st_mode) == 0o600
assert stat.S_IMODE(os.stat(d).st_mode) == 0o700
PY

out="$(FAKE_QODER_JSON="$SECOND_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-s2" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" -k worker -w "$FIXTURES" -l s2 -- "second task")"
rc=$?
assert_eq "session second rc" "$rc" 0
assert_contains "session second resumed" "$out" '"resumed": true'
assert_contains "session second total" "$out" '"credits": 1.25'
assert_contains "session second delta" "$out" '"credits_run": 0.75'
args="$(cat "$TOP/args-s2")"
has_line "session second -r" "-r"
has_line "session second id" "sess-1"
python3 -I - "$TOP/state-sess/sessions/qoder/worker.json" <<'PY' && ok || bad "session mapping runs counter"
import json, sys
doc = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert doc["session_id"] == "sess-1" and doc["runs"] == 2 and doc["credits_total"] == 1.25
PY

out="$(FAKE_QODER_ARGS_FILE="$TOP/args-s3" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" --dry-run -k worker -w "$FIXTURES" -- "dry")"
rc=$?
assert_eq "session dry rc" "$rc" 0
assert_contains "session dry resume id" "$out" '"sess-1"'

out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-s4" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" -k worker --new-session -w "$FIXTURES" -l s4 -- "fresh task")"
rc=$?
assert_eq "session new rc" "$rc" 0
assert_contains "session new resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-s4")"
print -r -- "$args" | grep -Fxq -- "-r" && bad "new-session unexpected resume" || ok

out="$("$RUN" -k 'bad key' -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "bad session key rc" "$rc" 2
assert_contains "bad session key msg" "$out" 'invalid session key'

finish
