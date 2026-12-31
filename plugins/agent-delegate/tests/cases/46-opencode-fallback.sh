#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 46. opencode adapter: default model fails, fallback model is tried ------
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_FAIL_MODEL="opencode/deepseek-v4.1-flash-free" \
  FAKE_OPENCODE_FAIL_NDJSON_FILE="$DATA/opencode-error.ndjson" FAKE_OPENCODE_FAIL_EXIT=1 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-fb" FAKE_OPENCODE_ARGS_LOG="$TOP/args-log-oc-fb" \
  FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-fb" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-fb" \
  "$RUN" -a opencode -w "$FIXTURES" -l fb-ok -- "fallback task")"
rc=$?
assert_eq "oc fallback rc" "$rc" 0
assert_contains "oc fallback ok" "$out" '"ok": true'
assert_contains "oc fallback result" "$out" '"result": "pong"'
assert_contains "oc fallback model" "$out" '"model": "openrouter/z-ai/glm-5.3:free"'
assert_contains "oc fallback session" "$out" '"session_id": "ses_opencode_ok"'
python3 -I - "$out" "$TOP/state-oc-fb/runs.jsonl" <<'PY' && ok || bad "oc fallback record fields and single ledger line"
import json, sys
rec = json.loads(sys.argv[1])
attempts = rec.get("attempted_models")
assert isinstance(attempts, list) and len(attempts) == 2, attempts
assert attempts[0]["model"] == "opencode/deepseek-v4.1-flash-free" and attempts[0]["ok"] is False
assert "Model unavailable" in (attempts[0].get("error") or "")
assert attempts[1]["model"] == "openrouter/z-ai/glm-5.3:free" and attempts[1]["ok"] is True
lines = [l for l in open(sys.argv[2], encoding="utf-8").read().splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
logged = json.loads(lines[0])
assert logged["model"] == "openrouter/z-ai/glm-5.3:free"
assert all("error" not in a for a in logged["attempted_models"])
assert "error" not in logged and "result" not in logged
PY
assert_eq "oc fallback two calls" "$(grep -c '^ARGS ' "$TOP/args-log-oc-fb")" 2
print -r -- "$(cat "$TOP/args-log-oc-fb")" | grep -Fq -- "--model opencode/deepseek-v4.1-flash-free" && ok || bad "oc fallback first model arg"
print -r -- "$(cat "$TOP/args-log-oc-fb")" | grep -Fq -- "--model openrouter/z-ai/glm-5.3:free" && ok || bad "oc fallback second model arg"
print -r -- "$(cat "$TOP/args-log-oc-fb")" | grep -Fq -- "--session ses_opencode_err" && ok || bad "oc fallback carries failed session id"
assert_eq "oc fallback stdin" "$(cat "$TOP/stdin-oc-fb")" "fallback task"

# All models in the chain fail: last attempt is reported, one ledger line.
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_FAIL_MODEL="opencode/deepseek-v4.1-flash-free,openrouter/z-ai/glm-5.3:free" \
  FAKE_OPENCODE_FAIL_NDJSON_FILE="$DATA/opencode-error.ndjson" FAKE_OPENCODE_FAIL_EXIT=1 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-fb-all" FAKE_OPENCODE_ARGS_LOG="$TOP/args-log-oc-fb-all" \
  FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-fb-all" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-fb-all" \
  "$RUN" -a opencode -w "$FIXTURES" -l fb-all -- "fallback all fail" 2>"$TOP/err-oc-fb-all")"
rc=$?
assert_eq "oc fallback all-fail rc" "$rc" 1
assert_contains "oc fallback all-fail ok" "$out" '"ok": false'
assert_contains "oc fallback all-fail model" "$out" '"model": "openrouter/z-ai/glm-5.3:free"'
assert_contains "oc fallback all-fail error" "$out" 'Model unavailable: opencode/does-not-exist'
assert_contains "oc fallback stderr switch" "$(cat "$TOP/err-oc-fb-all")" "retrying with openrouter/z-ai/glm-5.3:free"
python3 -I - "$out" <<'PY' && ok || bad "oc fallback all-fail attempts"
import json, sys
rec = json.loads(sys.argv[1])
attempts = rec.get("attempted_models")
assert isinstance(attempts, list) and len(attempts) == 2
assert all(a["ok"] is False and a.get("error") for a in attempts)
PY

# Explicit -m pins one model and never falls back.
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_FAIL_MODEL="opencode/deepseek-v4.1-flash-free" \
  FAKE_OPENCODE_FAIL_NDJSON_FILE="$DATA/opencode-error.ndjson" FAKE_OPENCODE_FAIL_EXIT=1 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-fb-pin" FAKE_OPENCODE_ARGS_LOG="$TOP/args-log-oc-fb-pin" \
  FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-fb-pin" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-fb-pin" \
  "$RUN" -a opencode -m opencode/deepseek-v4.1-flash-free -w "$FIXTURES" -l fb-pin -- "pinned")"
rc=$?
assert_eq "oc fallback pinned rc" "$rc" 1
assert_contains "oc fallback pinned model" "$out" '"model": "opencode/deepseek-v4.1-flash-free"'
assert_contains "oc fallback pinned ok" "$out" '"ok": false'
print -r -- "$out" | grep -Fq "attempted_models" && bad "oc fallback pinned should not list attempts" || ok
assert_eq "oc fallback pinned one call" "$(grep -c '^ARGS ' "$TOP/args-log-oc-fb-pin")" 1

# An attempt that already produced steps/output is not retried on the fallback.
cat > "$TOP/tool-calls.ndjson" <<'EOF'
{"type":"step_start","timestamp":1,"sessionID":"ses_tool","part":{"messageID":"m1","type":"step-start"}}
{"type":"step_finish","timestamp":2,"sessionID":"ses_tool","part":{"messageID":"m1","type":"step-finish","reason":"tool-calls","cost":0}}
EOF
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_FAIL_MODEL="opencode/deepseek-v4.1-flash-free" \
  FAKE_OPENCODE_FAIL_NDJSON_FILE="$TOP/tool-calls.ndjson" FAKE_OPENCODE_FAIL_EXIT=0 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-fb-work" FAKE_OPENCODE_ARGS_LOG="$TOP/args-log-oc-fb-work" \
  FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-fb-work" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-fb-work" \
  "$RUN" -a opencode -w "$FIXTURES" -l fb-work -- "partial task" 2>"$TOP/err-oc-fb-work")"
rc=$?
assert_eq "oc fallback partial-work rc" "$rc" 1
assert_contains "oc fallback partial-work error" "$out" 'opencode ended after tool calls without a final response'
assert_contains "oc fallback partial-work stderr" "$(cat "$TOP/err-oc-fb-work")" "not retrying"
assert_eq "oc fallback partial-work one call" "$(grep -c '^ARGS ' "$TOP/args-log-oc-fb-work")" 1
print -r -- "$out" | grep -Fq "attempted_models" && bad "oc fallback partial-work should not list attempts" || ok

# running-model updates the live running record's model for status/watch.
run_state="$TOP/running-model.json"
python3 -I "${PLUGIN}/scripts/agent-state.py" running-start --file "$run_state" --pid $$ \
  --agent opencode --model opencode/deepseek-v4.1-flash-free --interval 5 >/dev/null
python3 -I "${PLUGIN}/scripts/agent-state.py" running-model --file "$run_state" --model openrouter/z-ai/glm-5.3:free
assert_eq "oc running-model update" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["model"])' "$run_state")" "openrouter/z-ai/glm-5.3:free"

finish
