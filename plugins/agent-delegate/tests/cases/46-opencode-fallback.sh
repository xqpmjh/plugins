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
assert_contains "oc fallback model" "$out" '"model": "opencode/mimo-v2.6-flash-free"'
assert_contains "oc fallback session" "$out" '"session_id": "ses_opencode_ok"'
python3 -I - "$out" "$TOP/state-oc-fb/runs.jsonl" <<'PY' && ok || bad "oc fallback record fields and single ledger line"
import json, sys
rec = json.loads(sys.argv[1])
attempts = rec.get("attempted_models")
assert isinstance(attempts, list) and len(attempts) == 2, attempts
assert attempts[0]["model"] == "opencode/deepseek-v4.1-flash-free" and attempts[0]["ok"] is False
assert "Model unavailable" in (attempts[0].get("error") or "")
assert attempts[1]["model"] == "opencode/mimo-v2.6-flash-free" and attempts[1]["ok"] is True
lines = [l for l in open(sys.argv[2], encoding="utf-8").read().splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
logged = json.loads(lines[0])
assert logged["model"] == "opencode/mimo-v2.6-flash-free"
assert all("error" not in a for a in logged["attempted_models"])
assert "error" not in logged and "result" not in logged
PY
assert_eq "oc fallback two calls" "$(grep -c '^ARGS ' "$TOP/args-log-oc-fb")" 2
print -r -- "$(cat "$TOP/args-log-oc-fb")" | grep -Fq -- "--model opencode/deepseek-v4.1-flash-free" && ok || bad "oc fallback first model arg"
print -r -- "$(cat "$TOP/args-log-oc-fb")" | grep -Fq -- "--model opencode/mimo-v2.6-flash-free" && ok || bad "oc fallback second model arg"
print -r -- "$(cat "$TOP/args-log-oc-fb")" | grep -Fq -- "--session ses_opencode_err" && ok || bad "oc fallback carries failed session id"
assert_eq "oc fallback stdin" "$(cat "$TOP/stdin-oc-fb")" "fallback task"

# Default and the Zen fallback both fail: OpenRouter model is tried last.
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_FAIL_MODEL="opencode/deepseek-v4.1-flash-free,opencode/mimo-v2.6-flash-free" \
  FAKE_OPENCODE_FAIL_NDJSON_FILE="$DATA/opencode-error.ndjson" FAKE_OPENCODE_FAIL_EXIT=1 \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-fb-or" FAKE_OPENCODE_ARGS_LOG="$TOP/args-log-oc-fb-or" \
  FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-fb-or" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-fb-or" \
  "$RUN" -a opencode -w "$FIXTURES" -l fb-or -- "fallback openrouter task" 2>"$TOP/err-oc-fb-or")"
rc=$?
assert_eq "oc fallback or rc" "$rc" 0
assert_contains "oc fallback or model" "$out" '"model": "openrouter/z-ai/glm-5.3:free"'
assert_contains "oc fallback or stderr zen switch" "$(cat "$TOP/err-oc-fb-or")" "retrying with opencode/mimo-v2.6-flash-free"
assert_contains "oc fallback or stderr or switch" "$(cat "$TOP/err-oc-fb-or")" "retrying with openrouter/z-ai/glm-5.3:free"
assert_eq "oc fallback or three calls" "$(grep -c '^ARGS ' "$TOP/args-log-oc-fb-or")" 3
assert_eq "oc fallback or session carry" "$(grep -c -- '--session ses_opencode_err' "$TOP/args-log-oc-fb-or")" 2
python3 -I - "$out" <<'PY' && ok || bad "oc fallback or attempts"
import json, sys
rec = json.loads(sys.argv[1])
attempts = rec.get("attempted_models")
assert isinstance(attempts, list) and len(attempts) == 3, attempts
assert [a["model"] for a in attempts] == [
    "opencode/deepseek-v4.1-flash-free",
    "opencode/mimo-v2.6-flash-free",
    "openrouter/z-ai/glm-5.3:free",
], attempts
assert [a["ok"] for a in attempts] == [False, False, True]
PY

# All models in the chain fail: last attempt is reported, one ledger line.
out="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_FAIL_MODEL="opencode/deepseek-v4.1-flash-free,opencode/mimo-v2.6-flash-free,openrouter/z-ai/glm-5.3:free" \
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
assert_contains "oc fallback stderr switch zen" "$(cat "$TOP/err-oc-fb-all")" "retrying with opencode/mimo-v2.6-flash-free"
assert_contains "oc fallback stderr switch" "$(cat "$TOP/err-oc-fb-all")" "retrying with openrouter/z-ai/glm-5.3:free"
python3 -I - "$out" "$TOP/state-oc-fb-all/runs.jsonl" <<'PY' && ok || bad "oc fallback all-fail attempts"
import json, sys
rec = json.loads(sys.argv[1])
attempts = rec.get("attempted_models")
assert isinstance(attempts, list) and len(attempts) == 3, attempts
assert all(a["ok"] is False and a.get("error") for a in attempts)
lines = [l for l in open(sys.argv[2], encoding="utf-8").read().splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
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

# Rate-limit failures wait (backoff) before the next model; three in a row stop the chain.
write_rl_ndjson() {
  printf '{"type":"error","timestamp":1,"sessionID":"ses_opencode_err","error":{"type":"FreeUsageLimitError","message":"%s"}}\n' "$1" > "$2"
}
run_oc_rl() {
  local name="$1" ndjson="$2" fail_models="$3"
  RL_OUT="$(FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
    FAKE_OPENCODE_FAIL_MODEL="$fail_models" \
    FAKE_OPENCODE_FAIL_NDJSON_FILE="$ndjson" FAKE_OPENCODE_FAIL_EXIT=1 \
    FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-$name" FAKE_OPENCODE_ARGS_LOG="$TOP/args-log-oc-$name" \
    FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-$name" \
    OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-$name" \
    "$RUN" -a opencode -w "$FIXTURES" -l "$name" -- "rate limit task" 2>"$TOP/err-oc-$name")"
  RL_RC=$?
  RL_ERR="$(cat "$TOP/err-oc-$name")"
  RL_CALLS="$(grep -c '^ARGS ' "$TOP/args-log-oc-$name")"
}
write_rl_ndjson "Free usage limit reached" "$TOP/rl.ndjson"
write_rl_ndjson "429 Too Many Requests; Retry-After: 0.05" "$TOP/rl-retry-after.ndjson"
write_rl_ndjson "429 Too Many Requests; Retry-After: 120" "$TOP/rl-retry-after-long.ndjson"

run_oc_rl rl-ok "$TOP/rl.ndjson" "opencode/deepseek-v4.1-flash-free"
assert_eq "oc rate-limit fallback rc" "$RL_RC" 0
assert_contains "oc rate-limit fallback model" "$RL_OUT" '"model": "opencode/mimo-v2.6-flash-free"'
assert_contains "oc rate-limit backoff stderr" "$RL_ERR" "rate-limited (Free usage limit reached (FreeUsageLimitError)); waiting 0.00s before retrying with opencode/mimo-v2.6-flash-free"
assert_eq "oc rate-limit fallback two calls" "$RL_CALLS" 2

run_oc_rl rl-all "$TOP/rl.ndjson" "opencode/deepseek-v4.1-flash-free,opencode/mimo-v2.6-flash-free,openrouter/z-ai/glm-5.3:free"
assert_eq "oc rate-limit chain rc" "$RL_RC" 1
assert_contains "oc rate-limit chain third switch" "$RL_ERR" "waiting 0.00s before retrying with openrouter/z-ai/glm-5.3:free"
assert_eq "oc rate-limit chain three calls" "$RL_CALLS" 3
[[ "$RL_ERR" != *"stopping the fallback chain"* ]] && ok || bad "oc rate-limit chain stop message on last model"

run_oc_rl rl-ra "$TOP/rl-retry-after.ndjson" "opencode/deepseek-v4.1-flash-free"
assert_eq "oc retry-after rc" "$RL_RC" 0
assert_contains "oc retry-after wait" "$RL_ERR" "waiting 0.05s before retrying with opencode/mimo-v2.6-flash-free"

run_oc_rl rl-ra-cap "$TOP/rl-retry-after-long.ndjson" "opencode/deepseek-v4.1-flash-free"
assert_eq "oc retry-after cap rc" "$RL_RC" 0
assert_contains "oc retry-after cap msg" "$RL_ERR" "Retry-After 120s (over the 60s cap)"
assert_contains "oc retry-after cap skip" "$RL_ERR" "not waiting, trying opencode/mimo-v2.6-flash-free"
assert_eq "oc retry-after cap two calls" "$RL_CALLS" 2
assert_contains "oc retry-after cap model" "$RL_OUT" '"model": "opencode/mimo-v2.6-flash-free"'

# running-model updates the live running record's model for status/watch.
run_state="$TOP/running-model.json"
python3 -I "${PLUGIN}/scripts/agent-state.py" running-start --file "$run_state" --pid $$ \
  --agent opencode --model opencode/deepseek-v4.1-flash-free --interval 5 >/dev/null
python3 -I "${PLUGIN}/scripts/agent-state.py" running-model --file "$run_state" --model openrouter/z-ai/glm-5.3:free
assert_eq "oc running-model update" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["model"])' "$run_state")" "openrouter/z-ai/glm-5.3:free"

finish
