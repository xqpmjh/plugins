#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

WB_OK="$(fixture workbuddy-success.json)"
WB_CR="$(fixture workbuddy-credits.json)"
WB_RESUME="$(fixture workbuddy-resume.json)"
WB_RESUME_MISSING_TS="$(fixture workbuddy-resume-missing-ts.json)"
WB_NDJSON="$(fixture workbuddy-ndjson.ndjson)"

# --- 41. workbuddy adapter: success, credits/models, resume filtering --------
out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-ok" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-ok" FAKE_CODEBUDDY_BASE_URL_FILE="$TOP/baseurl-wb-ok" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-ok" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l wb-test -- "只回答 pong")"
rc=$?
assert_eq "wb success rc" "$rc" 0
assert_contains "wb success ok" "$out" '"ok": true'
assert_contains "wb success agent" "$out" '"agent": "workbuddy"'
assert_contains "wb success label" "$out" '"label": "wb-test"'
assert_contains "wb success result" "$out" '"result": "pong-fixture-wb9"'
assert_contains "wb success model" "$out" '"model": "hy4.1-flash"'
assert_contains "wb success effort" "$out" '"reasoning_effort": "high"'
assert_contains "wb success session" "$out" '"session_id": "wb-sess-1"'
assert_contains "wb success subtype" "$out" '"subtype": "success"'
assert_contains "wb success credits" "$out" '"credits": 0'
assert_contains "wb success usage reported" "$out" '"usage_source": "reported"'
assert_contains "wb success models" "$out" '"hy4.1-flash-free"'
assert_contains "wb success num_turns" "$out" '"num_turns": 3'
assert_contains "wb success duration" "$out" '"duration_ms": 2100'
assert_contains "wb success duration_api" "$out" '"duration_api_ms": 2099'
assert_contains "wb success cost" "$out" '"cost_usd": 0'
assert_contains "wb success perm" "$out" '"permission_mode": "dont_ask"'
args="$(cat "$TOP/args-wb-ok")"
for line in -p --output-format json --permission-mode dontAsk --model hy4.1-flash --effort high; do
  print -r -- "$args" | grep -Fxq -- "$line" && ok || bad "wb arg missing: $line"
done
print -r -- "$args" | grep -Fxq -- "--resume" && bad "wb first call unexpected --resume" || ok
print -r -- "$args" | grep -Fq -- "只回答 pong" && bad "wb prompt leaked into argv" || ok
assert_eq "wb stdin" "$(cat "$TOP/stdin-wb-ok")" "只回答 pong"
assert_eq "wb base url default" "$(cat "$TOP/baseurl-wb-ok")" "https://www.codebuddy.cn/v2"
python3 -I - "$TOP/state-wb-ok/runs.jsonl" "$TOP/state-wb-ok" <<'PY' && ok || bad "wb state log record"
import json, os, stat, sys
log, state_dir = sys.argv[1], sys.argv[2]
rec = json.loads(open(log, encoding="utf-8").readline())
assert rec["agent"] == "workbuddy" and rec["ok"] is True and rec["is_error"] is False
assert rec["session_id"] == "wb-sess-1" and rec["model"] == "hy4.1-flash"
assert rec["reasoning_effort"] == "high" and rec["permission_mode"] == "dont_ask"
assert rec["credits"] == 0 and rec["credits_run"] == 0 and rec["usage_source"] == "reported"
assert rec["credits_scope"] == "run" and rec["models"] == ["hy4.1-flash-free"]
assert rec["duration_ms"] == 2100 and rec["duration_api_ms"] == 2099
assert "prompt_preview" not in rec and "result" not in rec and "error" not in rec
assert stat.S_IMODE(os.stat(log).st_mode) == 0o600
assert stat.S_IMODE(os.stat(state_dir).st_mode) == 0o700
PY
[[ ! -e "$TOP/state-wb-ok/sessions" ]] && ok || bad "no -k should not create session state"

out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-alt" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-alt" FAKE_CODEBUDDY_BASE_URL_FILE="$TOP/baseurl-wb-alt" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" CODEBUDDY_BASE_URL="https://alt.example/v2" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-alt" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l wb-alt -- "override")"
rc=$?
assert_eq "wb base url override rc" "$rc" 0
assert_eq "wb base url override" "$(cat "$TOP/baseurl-wb-alt")" "https://alt.example/v2"

out="$(FAKE_CODEBUDDY_JSON="$WB_CR" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-cred" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-cred" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-cred" \
  "$RUN" -a workbuddy -m deepseek-v4.1-flash -w "$FIXTURES" -l wb-cred -- "只回答 pong")"
rc=$?
assert_eq "wb credits rc" "$rc" 0
assert_contains "wb credits value" "$out" '"credits": 1'
assert_contains "wb credits_run" "$out" '"credits_run": 1'
assert_contains "wb credits model" "$out" '"model": "deepseek-v4.1-flash"'
assert_contains "wb credits models" "$out" '"deepseek-v4.1-flash"'
assert_contains "wb credits usage" "$out" '"usage_source": "reported"'

out="$(FAKE_CODEBUDDY_JSON="$WB_RESUME" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-resume" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-resume" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-resume" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l wb-resume -- "new task")"
rc=$?
assert_eq "wb resume filter rc" "$rc" 0
assert_contains "wb resume credits current run" "$out" '"credits": 0'
assert_contains "wb resume models current run" "$out" '"hy4.1-flash-free"'
[[ "$out" != *'"deepseek-v4.1-flash"'* ]] && ok || bad "wb resume counted history model"
python3 -I - "$out" <<'PY' && ok || bad "wb resume credits are not 5"
import json, sys
rec = json.loads(sys.argv[1])
assert rec["credits"] == 0 and rec["models"] == ["hy4.1-flash-free"], rec
PY

out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-ts1" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-ts1" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-ts" \
  "$RUN" -a workbuddy -k ts -w "$FIXTURES" -l ts1 -- "first")"
rc=$?
assert_eq "wb ts session first rc" "$rc" 0
out="$(FAKE_CODEBUDDY_JSON="$WB_RESUME_MISSING_TS" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-ts2" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-ts2" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-ts" \
  "$RUN" -a workbuddy -k ts -w "$FIXTURES" -l ts2 -- "resume")"
rc=$?
assert_eq "wb ts resume rc" "$rc" 0
args="$(cat "$TOP/args-wb-ts2")"
print -r -- "$args" | grep -Fxq -- "--resume" && ok || bad "wb ts resume missing --resume"
print -r -- "$args" | grep -Fxq -- "wb-sess-1" && ok || bad "wb ts resume missing session id"
python3 -I - "$out" <<'PY' && ok || bad "wb ts resume filter"
import json, sys
rec = json.loads(sys.argv[1])
assert rec["credits"] == 0 and rec["models"] == ["hy4.1-flash-free"], rec
PY

out="$(FAKE_CODEBUDDY_JSON="$WB_NDJSON" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-ndjson" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-ndjson" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-ndjson" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l wb-ndjson -- "只回答 pong")"
rc=$?
assert_eq "wb ndjson rc" "$rc" 0
assert_contains "wb ndjson result" "$out" '"result": "pong-ndjson"'
assert_contains "wb ndjson session" "$out" '"session_id": "wb-sess-ndjson"'
assert_contains "wb ndjson credits" "$out" '"credits": 0'
assert_contains "wb ndjson models" "$out" '"hy4.1-flash-free"'

# --- 41b. session key reuse --------------------------------------------------
out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-s1" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-s1" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-sess" \
  "$RUN" -a workbuddy -k work -w "$FIXTURES" -l s1 -- "first task")"
rc=$?
assert_eq "wb session first rc" "$rc" 0
assert_contains "wb session first resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-wb-s1")"
print -r -- "$args" | grep -Fxq -- "--resume" && bad "wb session first unexpected resume" || ok
python3 -I - "$TOP/state-wb-sess/sessions/workbuddy/work.json" <<'PY' && ok || bad "wb session mapping after first run"
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["session_id"] == "wb-sess-1" and doc["runs"] == 1 and doc["agent"] == "workbuddy"
PY

out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-s2" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-s2" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-sess" \
  "$RUN" -a workbuddy -k work -w "$FIXTURES" -l s2 -- "second task")"
rc=$?
assert_eq "wb session second rc" "$rc" 0
assert_contains "wb session second resumed" "$out" '"resumed": true'
args="$(cat "$TOP/args-wb-s2")"
print -r -- "$args" | grep -Fxq -- "--resume" && ok || bad "wb resume missing --resume"
print -r -- "$args" | grep -Fxq -- "wb-sess-1" && ok || bad "wb resume missing session id"
python3 -I - "$TOP/state-wb-sess/sessions/workbuddy/work.json" <<'PY' && ok || bad "wb session mapping runs counter"
import json, sys
doc = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert doc["session_id"] == "wb-sess-1" and doc["runs"] == 2
PY

out="$(FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-s3" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-s3" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-sess" \
  "$RUN" -a workbuddy --dry-run -k work -w "$FIXTURES" -- "dry")"
rc=$?
assert_eq "wb session dry rc" "$rc" 0
assert_contains "wb session dry resume id" "$out" '"wb-sess-1"'

out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-s4" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-s4" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-sess" \
  "$RUN" -a workbuddy -k work --new-session -w "$FIXTURES" -l s4 -- "fresh task")"
rc=$?
assert_eq "wb session new rc" "$rc" 0
assert_contains "wb session new resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-wb-s4")"
print -r -- "$args" | grep -Fxq -- "--resume" && bad "wb new-session unexpected resume" || ok

# --- 41c. prompt from stdin --------------------------------------------------
out="$(print -r -- "来自 stdin 的任务" | FAKE_CODEBUDDY_JSON="$WB_OK" \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-pipe" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-pipe" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-pipe" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l stdin-test)"
rc=$?
assert_eq "wb stdin rc" "$rc" 0
assert_eq "wb stdin prompt" "$(cat "$TOP/stdin-wb-pipe")" "来自 stdin 的任务"

finish
