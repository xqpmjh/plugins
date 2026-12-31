#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 45. opencode adapter: error events, exit codes, malformed output --------
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-error.ndjson" FAKE_OPENCODE_EXIT=1 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-err" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-err" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-err" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l err-test -- "fail")"
rc=$?
assert_eq "oc error event rc" "$rc" 1
assert_contains "oc error event ok" "$out" '"ok": false'
assert_contains "oc error event is_error" "$out" '"is_error": true'
assert_contains "oc error event message" "$out" 'Model unavailable: opencode/does-not-exist'
assert_contains "oc error event code" "$out" '"error_code": "provider.no-route"'
assert_contains "oc error event session" "$out" '"session_id": "ses_opencode_err"'
python3 -I - "$TOP/state-oc-err/runs.jsonl" <<'PY' && ok || bad "oc error state log redaction"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["ok"] is False and rec["is_error"] is True
assert "error" not in rec and "result" not in rec and "prompt_preview" not in rec
PY

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" FAKE_OPENCODE_EXIT=3 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-exit" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-exit" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-exit" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l exit-test -- "nonzero")"
rc=$?
assert_eq "oc nonzero rc" "$rc" 1
assert_contains "oc nonzero error" "$out" '"error": "opencode exited 3"'
assert_contains "oc nonzero exit_code" "$out" '"exit_code": 3'
assert_contains "oc nonzero ok" "$out" '"ok": false'
assert_contains "oc nonzero session" "$out" '"session_id": "ses_opencode_ok"'

out="$(FAKE_OPENCODE_JSON="not json at all" FAKE_OPENCODE_STDERR="login_required: 请先登录" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-bad" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-bad" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-bad" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l bad-test -- "garbage")"
rc=$?
assert_eq "oc malformed rc" "$rc" 1
assert_contains "oc malformed error" "$out" 'opencode produced no JSON events (exit 0)'
assert_contains "oc malformed stderr tail" "$out" 'login_required'
assert_contains "oc malformed ok" "$out" '"ok": false'

out="$(FAKE_OPENCODE_JSON='{"broken":' \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-malformed-json" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-malformed-json" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-malformed-json" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l bad-json-test -- "broken json")"
rc=$?
assert_eq "oc broken json rc" "$rc" 1
assert_contains "oc broken json malformed count" "$out" '(1 malformed JSON line(s))'
assert_contains "oc broken json ok" "$out" '"ok": false'

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-incomplete.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-incomplete" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-incomplete" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-incomplete" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l incomplete-test -- "truncated tool loop")"
rc=$?
assert_eq "oc incomplete tool step rc" "$rc" 1
assert_contains "oc incomplete tool step ok" "$out" '"ok": false'
assert_contains "oc incomplete tool step error" "$out" 'opencode ended after tool calls without a final response'
assert_contains "oc incomplete tool step reason" "$out" '"stop_reason": "tool-calls"'

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-no-finish.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-nofinish" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-nofinish" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-nofinish" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l nofinish-test -- "truncated stream")"
rc=$?
assert_eq "oc no finish rc" "$rc" 1
assert_contains "oc no finish ok" "$out" '"ok": false'
assert_contains "oc no finish error" "$out" 'opencode ended without a final step_finish'
assert_contains "oc no finish result" "$out" '"result": "partial"'
assert_contains "oc no finish part session" "$out" '"session_id": "ses_opencode_partial"'

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-retry.ndjson" FAKE_OPENCODE_EXIT=1 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-retry" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-retry" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-retry" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l retry-test -- "retry only")"
rc=$?
assert_eq "oc retry-only rc" "$rc" 1
assert_contains "oc retry-only ok" "$out" '"ok": false'
assert_contains "oc retry-only error" "$out" 'ECONNRESET: retry doomed'
assert_contains "oc retry-only code" "$out" '"error_code": "provider.transport"'
assert_contains "oc retry-only exit_code" "$out" '"exit_code": 1'

out="$(FAKE_OPENCODE_STDERR="provider fatal" FAKE_OPENCODE_EXIT=2 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-empty" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-empty" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-empty" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l empty-test -- "empty")"
rc=$?
assert_eq "oc empty output rc" "$rc" 1
assert_contains "oc empty output error" "$out" 'opencode produced no JSON events (exit 2): provider fatal'
assert_contains "oc empty output ok" "$out" '"ok": false'

out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-error.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-err0" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-err0" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-err0" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l err0-test -- "fail zero exit")"
rc=$?
assert_eq "oc error exit0 rc" "$rc" 1
assert_contains "oc error exit0 ok" "$out" '"ok": false'
assert_contains "oc error exit0 code" "$out" '"error_code": "provider.no-route"'

# --- 45b. opt-in content logging ---------------------------------------------
out="$(AGENT_DELEGATE_LOG_CONTENT=1 FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-content" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-content" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-content" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l content-test -- "记内容")"
rc=$?
assert_eq "oc content log rc" "$rc" 0
python3 -I - "$TOP/state-oc-content/runs.jsonl" <<'PY' && ok || bad "oc content opt-in log fields"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["result"] == "pong"
assert rec["prompt_preview"] == "记内容"
PY

finish
