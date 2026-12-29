#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 44. opencode adapter: success parsing, multi-step, sessions, stdin ------
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-ok" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-ok" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-ok" \
  "$RUN" -a opencode -w "$FIXTURES" -l oc-test -- "只回答 pong")"
rc=$?
assert_eq "oc success rc" "$rc" 0
assert_contains "oc success ok" "$out" '"ok": true'
assert_contains "oc success agent" "$out" '"agent": "opencode"'
assert_contains "oc success label" "$out" '"label": "oc-test"'
assert_contains "oc success result" "$out" '"result": "pong"'
assert_contains "oc success model" "$out" '"model": "opencode/deepseek-v4.1-flash-free"'
assert_contains "oc success session" "$out" '"session_id": "ses_opencode_ok"'
assert_contains "oc success stop reason" "$out" '"stop_reason": "stop"'
assert_contains "oc success turns" "$out" '"num_turns": 1'
assert_contains "oc success cost" "$out" '"cost_usd": 0'
assert_contains "oc success credits" "$out" '"credits": null'
assert_contains "oc success credits_run" "$out" '"credits_run": null'
assert_contains "oc success usage" "$out" '"usage_source": "unknown"'
assert_contains "oc success models" "$out" '"models": []'
assert_contains "oc success perm" "$out" '"permission_mode": "plan"'
args="$(cat "$TOP/args-oc-ok")"
for line in run --format json --agent plan --model opencode/deepseek-v4.1-flash-free; do
  print -r -- "$args" | grep -Fxq -- "$line" && ok || bad "oc arg missing: $line"
done
print -r -- "$args" | grep -Fxq -- "--session" && bad "oc first call unexpected --session" || ok
print -r -- "$args" | grep -Fq -- "只回答 pong" && bad "oc prompt leaked into argv" || ok
assert_eq "oc stdin" "$(cat "$TOP/stdin-oc-ok")" "只回答 pong"
python3 -I - "$TOP/state-oc-ok/runs.jsonl" "$TOP/state-oc-ok" <<'PY' && ok || bad "oc state log record"
import json, os, stat, sys
log, state_dir = sys.argv[1], sys.argv[2]
rec = json.loads(open(log, encoding="utf-8").readline())
assert rec["agent"] == "opencode" and rec["ok"] is True and rec["is_error"] is False
assert rec["session_id"] == "ses_opencode_ok"
assert rec["credits"] is None and rec["credits_run"] is None and rec["usage_source"] == "unknown"
assert rec["credits_scope"] == "run" and rec["cost_usd"] == 0 and rec["models"] == []
assert rec["num_turns"] == 1 and rec["stop_reason"] == "stop"
assert "prompt_preview" not in rec and "result" not in rec and "error" not in rec
assert stat.S_IMODE(os.stat(log).st_mode) == 0o600
assert stat.S_IMODE(os.stat(state_dir).st_mode) == 0o700
PY
[[ ! -e "$TOP/state-oc-ok/sessions" ]] && ok || bad "no -k should not create session state"

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-multistep.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-multi" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-multi" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-multi" \
  "$RUN" -a opencode -w "$FIXTURES" -l oc-multi -- "do work")"
rc=$?
assert_eq "oc multistep rc" "$rc" 0
assert_contains "oc multistep result" "$out" '"result": "final-answer-opencode"'
assert_contains "oc multistep session" "$out" '"session_id": "ses_opencode_multi"'
assert_contains "oc multistep turns" "$out" '"num_turns": 3'
assert_contains "oc multistep stop" "$out" '"stop_reason": "stop"'
python3 -I - "$out" <<'PY' && ok || bad "oc multistep cost sum and final text"
import json, sys
rec = json.loads(sys.argv[1])
assert abs(rec["cost_usd"] - 0.003) < 1e-9, rec
assert rec["result"] == "final-answer-opencode", rec
assert "checking the file" not in rec["result"], rec
PY

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-model" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-model" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-model" \
  "$RUN" -a opencode -m openai/gpt-5.4 -w "$FIXTURES" -l oc-model -- "只回答 pong")"
rc=$?
assert_eq "oc model override rc" "$rc" 0
assert_contains "oc model override record" "$out" '"model": "openai/gpt-5.4"'
args="$(cat "$TOP/args-oc-model")"
print -r -- "$args" | grep -Fxq -- "openai/gpt-5.4" && ok || bad "oc model arg missing"

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-top-message.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-top" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-top" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-top" \
  "$RUN" -a opencode -w "$FIXTURES" -l oc-top -- "join parts")"
rc=$?
assert_eq "oc top-level messageID rc" "$rc" 0
python3 -I - "$out" <<'PY' && ok || bad "oc top-level messageID join and model extraction"
import json, sys
rec = json.loads(sys.argv[1])
assert rec["result"] == "part-one\npart-two", rec
assert rec["models"] == ["opencode/top-model"], rec
assert rec["stop_reason"] == "stop", rec
PY

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-costs.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-costs" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-costs" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-costs" \
  "$RUN" -a opencode -w "$FIXTURES" -l oc-costs -- "costs")"
rc=$?
assert_eq "oc costs rc" "$rc" 0
python3 -I - "$out" <<'PY' && ok || bad "oc non-finite cost skipped and part session fallback"
import json, sys
rec = json.loads(sys.argv[1])
assert abs(rec["cost_usd"] - 0.002) < 1e-9, rec
assert rec["session_id"] == "ses_opencode_cost", rec
assert rec["num_turns"] == 2, rec
assert rec["result"] == "ok", rec
PY

# --- 44b. session key reuse --------------------------------------------------
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-s1" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-s1" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-sess" \
  "$RUN" -a opencode -k work -w "$FIXTURES" -l s1 -- "first task")"
rc=$?
assert_eq "oc session first rc" "$rc" 0
assert_contains "oc session first resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-oc-s1")"
print -r -- "$args" | grep -Fxq -- "--session" && bad "oc session first unexpected resume" || ok
python3 -I - "$TOP/state-oc-sess/sessions/opencode/work.json" <<'PY' && ok || bad "oc session mapping after first run"
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["session_id"] == "ses_opencode_ok" and doc["runs"] == 1 and doc["agent"] == "opencode"
PY

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-s2" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-s2" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-sess" \
  "$RUN" -a opencode -k work -w "$FIXTURES" -l s2 -- "second task")"
rc=$?
assert_eq "oc session second rc" "$rc" 0
assert_contains "oc session second resumed" "$out" '"resumed": true'
args="$(cat "$TOP/args-oc-s2")"
print -r -- "$args" | grep -Fxq -- "--session" && ok || bad "oc resume missing --session"
print -r -- "$args" | grep -Fxq -- "ses_opencode_ok" && ok || bad "oc resume missing session id"
python3 -I - "$TOP/state-oc-sess/sessions/opencode/work.json" <<'PY' && ok || bad "oc session mapping runs counter"
import json, sys
doc = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert doc["session_id"] == "ses_opencode_ok" and doc["runs"] == 2
PY

out="$(FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-s3" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-s3" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-sess" \
  "$RUN" -a opencode --dry-run -k work -w "$FIXTURES" -- "dry")"
rc=$?
assert_eq "oc session dry rc" "$rc" 0
assert_contains "oc session dry resume id" "$out" '"ses_opencode_ok"'

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-s4" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-s4" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-sess" \
  "$RUN" -a opencode -k work --new-session -w "$FIXTURES" -l s4 -- "fresh task")"
rc=$?
assert_eq "oc session new rc" "$rc" 0
assert_contains "oc session new resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-oc-s4")"
print -r -- "$args" | grep -Fxq -- "--session" && bad "oc new-session unexpected --session" || ok

# --- 44c. prompt from stdin --------------------------------------------------
out="$(print -r -- "来自 stdin 的任务" | FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-pipe" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-pipe" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-pipe" \
  "$RUN" -a opencode -w "$FIXTURES" -l stdin-test)"
rc=$?
assert_eq "oc stdin rc" "$rc" 0
assert_eq "oc stdin prompt" "$(cat "$TOP/stdin-oc-pipe")" "来自 stdin 的任务"

finish
