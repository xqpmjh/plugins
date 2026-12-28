#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

WB_OK="$(fixture workbuddy-success.json)"
WB_ERR="$(fixture workbuddy-error.json)"

# --- 42. workbuddy adapter: error JSON, exit code 0 with is_error ------------
out="$(FAKE_CODEBUDDY_JSON="$WB_ERR" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-err" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-err" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-err" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l err-test -- "fail")"
rc=$?
assert_eq "wb error json rc" "$rc" 1
assert_contains "wb error json ok" "$out" '"ok": false'
assert_contains "wb error json is_error" "$out" '"is_error": true'
assert_contains "wb error json message" "$out" 'model unavailable'
assert_contains "wb error json code" "$out" 'code internal_error'
assert_contains "wb error json session" "$out" '"session_id": "wb-sess-err"'
python3 -I - "$TOP/state-wb-err/runs.jsonl" <<'PY' && ok || bad "wb error state log redaction"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["ok"] is False and rec["is_error"] is True
assert "error" not in rec and "result" not in rec and "prompt_preview" not in rec
PY

out="$(FAKE_CODEBUDDY_JSON="$WB_OK" FAKE_CODEBUDDY_EXIT=3 FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-exit" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-exit" CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-exit" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l exit-test -- "nonzero")"
rc=$?
assert_eq "wb nonzero rc" "$rc" 1
assert_contains "wb nonzero error" "$out" '"error": "codebuddy exited 3"'
assert_contains "wb nonzero ok" "$out" '"ok": false'

out="$(FAKE_CODEBUDDY_JSON="not json at all" FAKE_CODEBUDDY_STDERR="login_required: 请先登录" \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-bad" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-bad" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-bad" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l bad-test -- "garbage")"
rc=$?
assert_eq "wb malformed rc" "$rc" 1
assert_contains "wb malformed error" "$out" 'codebuddy produced no JSON result'
assert_contains "wb malformed stderr tail" "$out" 'login_required'
assert_contains "wb malformed ok" "$out" '"ok": false'

out="$(FAKE_CODEBUDDY_JSON='[{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["login_required: 请先登录"],"error":{"code":"login_required"}}]' \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-login" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-login" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-login" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l login-test -- "not logged in")"
rc=$?
assert_eq "wb login required rc" "$rc" 1
assert_contains "wb login required code" "$out" '"error_code": "login_required"'
assert_contains "wb login required msg" "$out" 'login_required: 请先登录'

# --- 42b. opt-in content logging ---------------------------------------------
out="$(AGENT_DELEGATE_LOG_CONTENT=1 FAKE_CODEBUDDY_JSON="$WB_OK" \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-content" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-content" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-content" \
  "$RUN" -a workbuddy -w "$FIXTURES" -l content-test -- "记内容")"
rc=$?
assert_eq "wb content log rc" "$rc" 0
python3 -I - "$TOP/state-wb-content/runs.jsonl" <<'PY' && ok || bad "wb content opt-in log fields"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["result"] == "pong-fixture-wb9"
assert rec["prompt_preview"] == "记内容"
PY

finish
