#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

DOUBAO_OK="$(fixture doubao-success.json)"
DOUBAO_ERR="$(fixture doubao-error.json)"

# --- 22. doubao adapter: error JSON, exit code 0 with is_error --------------
out="$(FAKE_DOUBAO_JSON="$DOUBAO_ERR" FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-err" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-err" DOUBAO_BIN="$DOUBAO_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-err" \
  "$RUN" -a doubao -w "$FIXTURES" -l err-test -- "fail")"
rc=$?
assert_eq "doubao error json rc" "$rc" 1
assert_contains "doubao error json ok" "$out" '"ok": false'
assert_contains "doubao error json is_error" "$out" '"is_error": true'
assert_contains "doubao error json message" "$out" 'model unavailable'
assert_contains "doubao error json code" "$out" 'code internal_error'
assert_contains "doubao error json session" "$out" '"session_id": "doubao-sess-err"'
python3 -I - "$TOP/state-doubao-err/runs.jsonl" <<'PY' && ok || bad "doubao error state log redaction"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["ok"] is False and rec["is_error"] is True
assert "error" not in rec and "result" not in rec and "prompt_preview" not in rec
PY

out="$(FAKE_DOUBAO_JSON="$DOUBAO_OK" FAKE_DOUBAO_EXIT=3 FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-exit" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-exit" DOUBAO_BIN="$DOUBAO_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-exit" \
  "$RUN" -a doubao -w "$FIXTURES" -l exit-test -- "nonzero")"
rc=$?
assert_eq "doubao nonzero rc" "$rc" 1
assert_contains "doubao nonzero error" "$out" '"error": "doubao exited 3"'
assert_contains "doubao nonzero ok" "$out" '"ok": false'

out="$(FAKE_DOUBAO_JSON="not json at all" FAKE_DOUBAO_STDERR="login_required: 请先登录" \
  FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-bad" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-bad" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-bad" \
  "$RUN" -a doubao -w "$FIXTURES" -l bad-test -- "garbage")"
rc=$?
assert_eq "doubao malformed rc" "$rc" 1
assert_contains "doubao malformed error" "$out" 'produced no JSON result'
assert_contains "doubao malformed stderr tail" "$out" 'login_required'
assert_contains "doubao malformed ok" "$out" '"ok": false'

out="$(FAKE_DOUBAO_JSON='{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["login_required: 请先登录"],"error":{"code":"login_required"}}' \
  FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-login" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-login" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-login" \
  "$RUN" -a doubao -w "$FIXTURES" -l login-test -- "not logged in")"
rc=$?
assert_eq "doubao login required rc" "$rc" 1
assert_contains "doubao login required code" "$out" '"error_code": "login_required"'
assert_contains "doubao login required msg" "$out" 'login_required: 请先登录'

# --- 22b. opt-in content logging ---------------------------------------------
out="$(AGENT_DELEGATE_LOG_CONTENT=1 FAKE_DOUBAO_JSON="$DOUBAO_OK" \
  FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-content" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-content" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-content" \
  "$RUN" -a doubao -w "$FIXTURES" -l content-test -- "记内容")"
rc=$?
assert_eq "doubao content log rc" "$rc" 0
python3 -I - "$TOP/state-doubao-content/runs.jsonl" <<'PY' && ok || bad "doubao content opt-in log fields"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["result"] == "pong-fixture-9a1c"
assert rec["prompt_preview"] == "记内容"
PY

finish
