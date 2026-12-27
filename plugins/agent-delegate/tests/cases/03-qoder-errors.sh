#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

SUCCESS_JSON="$(fixture qoder-success.json)"
ERR_JSON="$(fixture qoder-error.json)"

# --- 7. error JSON (exit 0 from CLI, is_error true) --------------------------
out="$(FAKE_QODER_JSON="$ERR_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-err" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-err" \
  "$RUN" -w "$FIXTURES" -l err-test -- "fail")"
rc=$?
assert_eq "error json rc" "$rc" 1
assert_contains "error json ok" "$out" '"ok": false'
assert_contains "error json is_error" "$out" '"is_error": true'
assert_contains "error json message" "$out" 'boom (error_code 500)'
assert_eq "error state log lines" "$(wc -l < "$TOP/state-err/runs.jsonl" | tr -d ' ')" "1"
python3 -I - "$TOP/state-err/runs.jsonl" <<'PY' && ok || bad "error state log redaction"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["ok"] is False and rec["is_error"] is True
assert "error" not in rec and "result" not in rec and "prompt_preview" not in rec
PY

# --- 7b. opt-in content logging ---------------------------------------------
out="$(AGENT_DELEGATE_LOG_CONTENT=1 FAKE_QODER_JSON="$SUCCESS_JSON" \
  FAKE_QODER_ARGS_FILE="$TOP/args-content" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-content" \
  "$RUN" -w "$FIXTURES" -l content-test -- "记内容")"
rc=$?
assert_eq "content log rc" "$rc" 0
python3 -I - "$TOP/state-content/runs.jsonl" <<'PY' && ok || bad "content opt-in log fields"
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").readline())
assert rec["result"] == "pong-fixture-7f3a"
assert rec["prompt_preview"] == "记内容"
PY

# --- 8. malformed output (no JSON) -------------------------------------------
out="$(FAKE_QODER_JSON="not json at all" FAKE_QODER_ARGS_FILE="$TOP/args-bad" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-bad" \
  "$RUN" -w "$FIXTURES" -l bad-test -- "garbage")"
rc=$?
assert_eq "malformed rc" "$rc" 1
assert_contains "malformed error" "$out" 'produced no JSON result'
assert_contains "malformed ok" "$out" '"ok": false'

# --- 9. nonzero CLI exit with success-looking JSON ---------------------------
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_EXIT=3 FAKE_QODER_ARGS_FILE="$TOP/args-exit" \
  QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-exit" \
  "$RUN" -w "$FIXTURES" -l exit-test -- "nonzero")"
rc=$?
assert_eq "nonzero rc" "$rc" 1
assert_contains "nonzero error" "$out" 'qoderclicn exited 3'
assert_contains "nonzero ok" "$out" '"ok": false'

# --- 10. binary missing ------------------------------------------------------
out="$(QODERCLICN_BIN="$TOP/no-such-bin" AGENT_DELEGATE_STATE_DIR="$TOP/state-nobin" \
  "$RUN" -w "$FIXTURES" -- "no binary")"
rc=$?
assert_eq "missing bin rc" "$rc" 1
assert_contains "missing bin error" "$out" 'qoderclicn not found'

# --- 11. usage errors --------------------------------------------------------
out="$("$RUN" -w "$FIXTURES" -a nope -- "x" 2>&1)"
rc=$?
assert_eq "unknown agent rc" "$rc" 2
assert_contains "unknown agent msg" "$out" 'unknown agent: nope'

out="$("$RUN" -w "$FIXTURES" -a '../evil' -- "x" 2>&1)"
rc=$?
assert_eq "invalid agent rc" "$rc" 2
assert_contains "invalid agent msg" "$out" 'invalid agent'

out="$("$RUN" -w "$FIXTURES" "" 2>&1)"
rc=$?
assert_eq "empty prompt rc" "$rc" 2
assert_contains "empty prompt msg" "$out" 'empty prompt'

out="$("$RUN" -w "$TOP/no-such-dir" -- "x" 2>&1)"
rc=$?
assert_eq "bad cwd rc" "$rc" 2
assert_contains "bad cwd msg" "$out" 'cwd is not a directory'

# --- 12. permission allowlist ------------------------------------------------
out="$(FAKE_QODER_ARGS_FILE="$TOP/args-perm" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-perm" \
  "$RUN" -P bypass_permissions -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "bypass perm rc" "$rc" 2
assert_contains "bypass perm msg" "$out" "permission mode 'bypass_permissions' is not allowed for qoder"
[[ ! -e "$TOP/args-perm" ]] && ok || bad "rejected permission mode invoked the CLI"

# --- 13. state log failure prints the sandbox-shape hint ----------------------
: > "$TOP/state-not-dir"
err="$TOP/state-log-err.txt"
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-logfail" \
  QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-not-dir" \
  "$RUN" -w "$FIXTURES" -- "prompt" 2>"$err")"
rc=$?
assert_eq "state log failure rc" "$rc" 0
assert_contains "state log failure record" "$out" '"ok": true'
err_text="$(<"$err")"
assert_contains "state log failure warning" "$err_text" 'cannot write state log'
assert_contains "state log failure hint" "$err_text" '--prompt-file'

finish
