#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

DOUBAO_OK="$(fixture doubao-success.json)"

# --- 21. doubao adapter: successful run and session reuse -------------------
out="$(FAKE_DOUBAO_JSON="$DOUBAO_OK" FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-ok" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-ok" DOUBAO_BIN="$DOUBAO_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-ok" \
  "$RUN" -a doubao -w "$FIXTURES" -l doubao-test -- "只回答 pong")"
rc=$?
assert_eq "doubao success rc" "$rc" 0
assert_contains "doubao success ok" "$out" '"ok": true'
assert_contains "doubao success agent" "$out" '"agent": "doubao"'
assert_contains "doubao success label" "$out" '"label": "doubao-test"'
assert_contains "doubao success result" "$out" '"result": "pong-fixture-9a1c"'
assert_contains "doubao success model" "$out" '"model": "person-deepseek-v4-1-flash-261017"'
assert_contains "doubao success effort" "$out" '"reasoning_effort": "high"'
assert_contains "doubao success session" "$out" '"session_id": "doubao-sess-1"'
assert_contains "doubao success subtype" "$out" '"subtype": "success"'
assert_contains "doubao success stop" "$out" '"stop_reason": "success"'
assert_contains "doubao success credits null" "$out" '"credits": null'
assert_contains "doubao success usage unknown" "$out" '"usage_source": "unknown"'
assert_contains "doubao success perm" "$out" '"permission_mode": "ask_risky"'
args="$(cat "$TOP/args-doubao-ok")"
for line in -C "$FIXTURES" -p - --model person-deepseek-v4-1-flash-261017 --effort high --permission-mode ask_risky --output-format json; do
  print -r -- "$args" | grep -Fxq -- "$line" && ok || bad "doubao arg missing: $line"
done
print -r -- "$args" | grep -Fxq -- "--resume" && bad "doubao first call unexpected --resume" || ok
assert_eq "doubao stdin" "$(cat "$TOP/stdin-doubao-ok")" "只回答 pong"
python3 -I - "$TOP/state-doubao-ok/runs.jsonl" "$TOP/state-doubao-ok" <<'PY' && ok || bad "doubao state log record"
import json, os, stat, sys
log, state_dir = sys.argv[1], sys.argv[2]
rec = json.loads(open(log, encoding="utf-8").readline())
assert rec["agent"] == "doubao" and rec["ok"] is True and rec["is_error"] is False
assert rec["session_id"] == "doubao-sess-1"
assert rec["credits"] is None and rec["credits_run"] is None
assert rec["usage_source"] == "unknown" and rec["credits_scope"] == "run"
assert rec["models"] == []
assert isinstance(rec["duration_ms"], int) and rec["duration_ms"] >= 0
assert "prompt_preview" not in rec and "result" not in rec and "error" not in rec
assert stat.S_IMODE(os.stat(log).st_mode) == 0o600
assert stat.S_IMODE(os.stat(state_dir).st_mode) == 0o700
PY
[[ ! -e "$TOP/state-doubao-ok/sessions" ]] && ok || bad "no -k should not create session state"

# --- 21b. model/effort overrides and session key reuse ----------------------
out="$(FAKE_DOUBAO_JSON="$DOUBAO_OK" FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-s1" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-s1" DOUBAO_BIN="$DOUBAO_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-sess" \
  "$RUN" -a doubao -k work -m doubao-pro -r low -w "$FIXTURES" -l s1 -- "first task")"
rc=$?
assert_eq "doubao session first rc" "$rc" 0
assert_contains "doubao session first resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-doubao-s1")"
has_line "doubao session first model" "doubao-pro"
has_line "doubao session first effort" "low"
print -r -- "$args" | grep -Fxq -- "--resume" && bad "doubao session first unexpected resume" || ok
python3 -I - "$TOP/state-doubao-sess/sessions/doubao/work.json" <<'PY' && ok || bad "doubao session mapping after first run"
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["session_id"] == "doubao-sess-1" and doc["runs"] == 1 and doc["agent"] == "doubao"
PY

out="$(FAKE_DOUBAO_JSON="$DOUBAO_OK" FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-s2" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-s2" DOUBAO_BIN="$DOUBAO_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-sess" \
  "$RUN" -a doubao -k work -w "$FIXTURES" -l s2 -- "second task")"
rc=$?
assert_eq "doubao session second rc" "$rc" 0
assert_contains "doubao session second resumed" "$out" '"resumed": true'
args="$(cat "$TOP/args-doubao-s2")"
print -r -- "$args" | grep -Fxq -- "--resume" && ok || bad "doubao resume missing --resume"
print -r -- "$args" | grep -Fxq -- "doubao-sess-1" && ok || bad "doubao resume missing session id"
python3 -I - "$TOP/state-doubao-sess/sessions/doubao/work.json" <<'PY' && ok || bad "doubao session mapping runs counter"
import json, sys
doc = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert doc["session_id"] == "doubao-sess-1" and doc["runs"] == 2
PY

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-s3" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-s3" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-sess" \
  "$RUN" -a doubao --dry-run -k work -w "$FIXTURES" -- "dry")"
rc=$?
assert_eq "doubao session dry rc" "$rc" 0
assert_contains "doubao session dry resume id" "$out" '"doubao-sess-1"'

out="$(FAKE_DOUBAO_JSON="$DOUBAO_OK" FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-s4" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-s4" DOUBAO_BIN="$DOUBAO_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-sess" \
  "$RUN" -a doubao -k work --new-session -w "$FIXTURES" -l s4 -- "fresh task")"
rc=$?
assert_eq "doubao session new rc" "$rc" 0
assert_contains "doubao session new resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-doubao-s4")"
print -r -- "$args" | grep -Fxq -- "--resume" && bad "doubao new-session unexpected resume" || ok

# --- 21c. prompt from stdin --------------------------------------------------
out="$(print -r -- "来自 stdin 的任务" | FAKE_DOUBAO_JSON="$DOUBAO_OK" \
  FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-pipe" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-pipe" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-pipe" \
  "$RUN" -a doubao -w "$FIXTURES" -l stdin-test)"
rc=$?
assert_eq "doubao stdin rc" "$rc" 0
assert_eq "doubao stdin prompt" "$(cat "$TOP/stdin-doubao-pipe")" "来自 stdin 的任务"

finish
