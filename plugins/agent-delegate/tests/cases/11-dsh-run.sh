#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

DSH_OK="$DATA/dsh-ok.ndjson"

# --- 15. dsh adapter: successful run and session reuse ------------------------
out="$(FAKE_DSH_NDJSON_FILE="$DSH_OK" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-ok" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-ok" DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-ok" \
  "$RUN" -a dsh -w "$FIXTURES" -l dsh-test -- "只回答 pong")"
rc=$?
assert_eq "dsh success rc" "$rc" 0
assert_contains "dsh success ok" "$out" '"ok": true'
assert_contains "dsh success agent" "$out" '"agent": "dsh"'
assert_contains "dsh success result" "$out" '"result": "pong-dsh-5c2a"'
assert_contains "dsh success session" "$out" '"session_id": "dsh-sess-1"'
assert_contains "dsh success stop" "$out" '"stop_reason": "completed"'
assert_contains "dsh success turns" "$out" '"num_turns": 1'
assert_contains "dsh success credits null" "$out" '"credits": null'
assert_contains "dsh success usage unknown" "$out" '"usage_source": "unknown"'
args="$(cat "$TOP/args-dsh-ok")"
for line in --profile headless --json --permission-mode workspace-write --approval-policy never -; do
  print -r -- "$args" | grep -Fxq -- "$line" && ok || bad "dsh arg missing: $line"
done
print -r -- "$args" | grep -Fxq -- "--session-id" && bad "dsh first call unexpected session id" || ok
assert_eq "dsh stdin" "$(cat "$TOP/stdin-dsh-ok")" "只回答 pong"
python3 -I - "$TOP/state-dsh-ok/runs.jsonl" <<'PY' && ok || bad "dsh state log record"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["agent"] == "dsh" and rec["ok"] is True
assert "result" not in rec
assert rec["credits"] is None and rec["credits_run"] is None
assert rec["usage_source"] == "unknown" and rec["credits_scope"] == "run"
PY

out="$(FAKE_DSH_NDJSON_FILE="$DSH_OK" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-s2" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-s2" DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-sess" \
  "$RUN" -a dsh -k work -w "$FIXTURES" -- "first")"
rc=$?
assert_eq "dsh session first rc" "$rc" 0
out="$(FAKE_DSH_NDJSON_FILE="$DSH_OK" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-s2b" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-s2b" DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-sess" \
  "$RUN" -a dsh -k work -w "$FIXTURES" -- "second")"
rc=$?
assert_eq "dsh session second rc" "$rc" 0
assert_contains "dsh session resumed" "$out" '"resumed": true'
args="$(cat "$TOP/args-dsh-s2b")"
print -r -- "$args" | grep -Fxq -- "--session-id" && ok || bad "dsh resume missing --session-id"
print -r -- "$args" | grep -Fxq -- "dsh-sess-1" && ok || bad "dsh resume missing session id"
python3 -I - "$TOP/state-dsh-sess/sessions/dsh/work.json" <<'PY' && ok || bad "dsh session mapping"
import json, sys
doc = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert doc["session_id"] == "dsh-sess-1" and doc["agent"] == "dsh" and doc["runs"] == 2
PY

finish
