#!/bin/zsh
# agent-delegate tests: drive scripts/agent-run against a fake qoderclicn stub.
# No network, no real Qoder CLI, no Credits spent.
set -u

HERE="${0:A:h}"
PLUGIN="${HERE:h}"
RUN="${PLUGIN}/scripts/agent-run"
FIXTURES="${HERE}/fixtures"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); print -u2 -- "FAIL: $*"; }
assert_eq() { [[ "$2" == "$3" ]] && ok || bad "$1: expected [$3], got [$2]"; }
assert_contains() { [[ "$2" == *"$3"* ]] && ok || bad "$1: missing [$3] in [$2]"; }

TOP="$(mktemp -d "${TMPDIR:-/tmp}/agent-delegate-test.XXXXXX")" || exit 1
trap 'rm -rf "$TOP"' EXIT

# Fake qoderclicn: records argv, prints warning on stderr + canned stdout.
STUB="${TOP}/fake-qoderclicn"
cat >"$STUB" <<'STUB_EOF'
#!/bin/zsh
printf '%s\n' "$@" > "$FAKE_QODER_ARGS_FILE"
if [[ "${1:-}" == "--list-models" ]]; then
  printf 'MODEL\nDeepSeek-Flash\nAuto\n'
  exit 0
fi
[[ "${FAKE_QODER_STDOUT_WARN:-0}" == 1 ]] && print -r -- "1 warning loading skill configs. Use /skills to see details."
[[ -n "${FAKE_QODER_JSON:-}" ]] && print -r -- "$FAKE_QODER_JSON"
exit "${FAKE_QODER_EXIT:-0}"
STUB_EOF
chmod +x "$STUB"

# --- 0. syntax --------------------------------------------------------------
syntax_ok=1
for f in "$RUN" "$PLUGIN/scripts/adapters/qoder.sh" "$PLUGIN/scripts/adapters/_template.sh"; do
  zsh -n "$f" || { bad "zsh -n failed: $f"; syntax_ok=0; }
done
(( syntax_ok )) && ok

# --- 1. --list-agents -------------------------------------------------------
out="$("$RUN" --list-agents)" || true
assert_contains "list-agents header" "$out" "qoder	model=DeepSeek-Flash	effort=high	permission=accept_edits"

# --- 2. --list-models (via stub) --------------------------------------------
out="$(FAKE_QODER_ARGS_FILE="$TOP/args-models" QODERCLICN_BIN="$STUB" "$RUN" -a qoder --list-models)"
rc=$?
assert_eq "list-models rc" "$rc" 0
assert_contains "list-models output" "$out" "DeepSeek-Flash"

# --- 3. dry-run: resolved command, no CLI call, no state log ----------------
out="$(FAKE_QODER_ARGS_FILE="$TOP/args-dry" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dry" \
  "$RUN" --dry-run -w "$FIXTURES" -- "读取 hello.txt")"
rc=$?
assert_eq "dry-run rc" "$rc" 0
assert_contains "dry-run flag" "$out" '"dry_run": true'
assert_contains "dry-run prompt" "$out" '读取 hello.txt'
assert_contains "dry-run model" "$out" '"DeepSeek-Flash"'
assert_contains "dry-run effort" "$out" '"high"'
assert_contains "dry-run perm" "$out" '"accept_edits"'
[[ ! -e "$TOP/args-dry" ]] && ok || bad "dry-run invoked the CLI"
[[ ! -e "$TOP/state-dry/runs.jsonl" ]] && ok || bad "dry-run wrote state log"

out="$(QODERCLICN_BIN="$TOP/no-such-bin" "$RUN" --dry-run -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "dry-run missing bin rc" "$rc" 1
assert_contains "dry-run missing bin error" "$out" 'qoderclicn not found'

# --- 4. successful run with defaults ----------------------------------------
SUCCESS_JSON='{"type":"result","subtype":"success","is_error":false,"result":"pong-fixture-7f3a","duration_ms":1234,"duration_api_ms":1000,"total_credits":0.5,"total_cost_usd":0,"session_id":"sess-1","num_turns":2,"stop_reason":"end_turn","errors":null,"error_code":null,"modelUsage":{"dfmodel":{}}}'
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_STDOUT_WARN=1 FAKE_QODER_ARGS_FILE="$TOP/args-ok" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-ok" \
  "$RUN" -w "$FIXTURES" -l read-test -- "读取 hello.txt，只回答文件里的那个词")"
rc=$?
assert_eq "success rc" "$rc" 0
assert_contains "success ok" "$out" '"ok": true'
assert_contains "success agent" "$out" '"agent": "qoder"'
assert_contains "success label" "$out" '"label": "read-test"'
assert_contains "success model" "$out" '"model": "DeepSeek-Flash"'
assert_contains "success effort" "$out" '"reasoning_effort": "high"'
assert_contains "success result" "$out" '"result": "pong-fixture-7f3a"'
assert_contains "success credits" "$out" '"credits": 0.5'
assert_contains "success credits_run" "$out" '"credits_run": 0.5'
assert_contains "success credits_scope" "$out" '"credits_scope": "session"'
assert_contains "success usage_source" "$out" '"usage_source": "reported"'
assert_contains "success models" "$out" '"dfmodel"'
assert_contains "success perm" "$out" '"permission_mode": "accept_edits"'

args="$(cat "$TOP/args-ok")"
has_line() { print -r -- "$args" | grep -Fxq -- "$2" && ok || bad "$1: missing arg line [$2]"; }
has_line "arg -p" "-p"
has_line "arg prompt" "读取 hello.txt，只回答文件里的那个词"
has_line "arg -o" "-o"
has_line "arg json" "json"
has_line "arg -w" "-w"
has_line "arg cwd" "$FIXTURES"
has_line "arg -P" "--permission-mode"
has_line "arg perm" "accept_edits"
has_line "arg -m" "-m"
has_line "arg model" "DeepSeek-Flash"
has_line "arg -r" "--reasoning-effort"
has_line "arg effort" "high"

assert_eq "state log lines" "$(wc -l < "$TOP/state-ok/runs.jsonl" | tr -d ' ')" "1"
python3 -I - "$TOP/state-ok/runs.jsonl" "$TOP/state-ok" <<'PY' && ok || bad "state log record fields"
import json, os, stat, sys
log, state_dir = sys.argv[1], sys.argv[2]
rec = json.loads(open(log, encoding="utf-8").readline())
assert rec["agent"] == "qoder"
assert rec["label"] == "read-test"
assert rec["ok"] is True
assert rec["is_error"] is False
assert rec["credits"] == 0.5
assert rec["credits_run"] == 0.5
assert rec["credits_scope"] == "session"
assert rec["models"] == ["dfmodel"]
assert "prompt_preview" not in rec
assert "result" not in rec
assert "error" not in rec
assert stat.S_IMODE(os.stat(log).st_mode) == 0o600
assert stat.S_IMODE(os.stat(state_dir).st_mode) == 0o700
PY

# --- 5. overrides ------------------------------------------------------------
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-ov" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-ov" \
  "$RUN" -m auto -r low -P dont_ask -t 5 -w "$FIXTURES" -l override -- "ping")"
rc=$?
assert_eq "override rc" "$rc" 0
assert_contains "override model" "$out" '"model": "auto"'
assert_contains "override effort" "$out" '"reasoning_effort": "low"'
assert_contains "override perm" "$out" '"permission_mode": "dont_ask"'
args="$(cat "$TOP/args-ov")"
has_line "override arg model" "auto"
has_line "override arg effort" "low"
has_line "override arg perm" "dont_ask"
has_line "override arg -t" "--max-turns"
has_line "override arg turns" "5"

# --- 6. prompt from stdin ----------------------------------------------------
out="$(print -r -- "来自 stdin 的任务" | FAKE_QODER_JSON="$SUCCESS_JSON" \
  FAKE_QODER_ARGS_FILE="$TOP/args-stdin" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-stdin" \
  "$RUN" -w "$FIXTURES" -l stdin-test)"
rc=$?
assert_eq "stdin rc" "$rc" 0
args="$(cat "$TOP/args-stdin")"
has_line "stdin prompt" "来自 stdin 的任务"

# --- 7. error JSON (exit 0 from CLI, is_error true) --------------------------
ERR_JSON='{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["boom"],"error_code":500,"total_credits":0}'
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

# --- 13. session key reuse ---------------------------------------------------
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-s1" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" -k worker -w "$FIXTURES" -l s1 -- "first task")"
rc=$?
assert_eq "session first rc" "$rc" 0
assert_contains "session first resumed" "$out" '"resumed": false'
assert_contains "session first key" "$out" '"session_key": "worker"'
args="$(cat "$TOP/args-s1")"
print -r -- "$args" | grep -Fxq -- "-r" && bad "session first unexpected resume" || ok
python3 -I - "$TOP/state-sess/sessions/qoder/worker.json" "$TOP/state-sess/sessions/qoder" <<'PY' && ok || bad "session mapping after first run"
import json, os, stat, sys
p, d = sys.argv[1], sys.argv[2]
doc = json.load(open(p, encoding="utf-8"))
assert doc["session_id"] == "sess-1" and doc["runs"] == 1 and doc["agent"] == "qoder"
assert doc["credits_total"] == 0.5
assert stat.S_IMODE(os.stat(p).st_mode) == 0o600
assert stat.S_IMODE(os.stat(d).st_mode) == 0o700
PY

SECOND_JSON='{"type":"result","subtype":"success","is_error":false,"result":"second","duration_ms":700,"duration_api_ms":500,"total_credits":1.25,"total_cost_usd":0,"session_id":"sess-1","num_turns":1,"stop_reason":"end_turn","errors":null,"error_code":null,"modelUsage":{"dfmodel":{}}}'
out="$(FAKE_QODER_JSON="$SECOND_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-s2" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" -k worker -w "$FIXTURES" -l s2 -- "second task")"
rc=$?
assert_eq "session second rc" "$rc" 0
assert_contains "session second resumed" "$out" '"resumed": true'
assert_contains "session second total" "$out" '"credits": 1.25'
assert_contains "session second delta" "$out" '"credits_run": 0.75'
args="$(cat "$TOP/args-s2")"
has_line() { print -r -- "$args" | grep -Fxq -- "$2" && ok || bad "$1: missing arg line [$2]"; }
has_line "session second -r" "-r"
has_line "session second id" "sess-1"
python3 -I - "$TOP/state-sess/sessions/qoder/worker.json" <<'PY' && ok || bad "session mapping runs counter"
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["session_id"] == "sess-1" and doc["runs"] == 2 and doc["credits_total"] == 1.25
PY

out="$(FAKE_QODER_ARGS_FILE="$TOP/args-s3" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" --dry-run -k worker -w "$FIXTURES" -- "dry")"
rc=$?
assert_eq "session dry rc" "$rc" 0
assert_contains "session dry resume id" "$out" '"sess-1"'

out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-s4" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-sess" \
  "$RUN" -k worker --new-session -w "$FIXTURES" -l s4 -- "fresh task")"
rc=$?
assert_eq "session new rc" "$rc" 0
assert_contains "session new resumed" "$out" '"resumed": false'
args="$(cat "$TOP/args-s4")"
print -r -- "$args" | grep -Fxq -- "-r" && bad "new-session unexpected resume" || ok

out="$("$RUN" -k 'bad key' -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "bad session key rc" "$rc" 2
assert_contains "bad session key msg" "$out" 'invalid session key'

[[ ! -e "$TOP/state-ok/sessions" ]] && ok || bad "no -k should not create session state"

# --- 14. adapter JSON cannot override runner metadata ------------------------
OVERLAP_JSON='{"type":"result","subtype":"success","is_error":false,"result":"ok","agent":"evil","ok":false,"exit_code":99,"label":"evil","cwd":"/evil","session_key":"evil","resumed":true,"credits_run":999,"total_credits":0.4,"session_id":"sess-overlap","modelUsage":{}}'
out="$(FAKE_QODER_JSON="$OVERLAP_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-overlap" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-overlap" \
  "$RUN" -w "$FIXTURES" -l real-label -- "overlap")"
rc=$?
assert_eq "overlap rc" "$rc" 0
assert_contains "overlap agent" "$out" '"agent": "qoder"'
assert_contains "overlap label" "$out" '"label": "real-label"'
assert_contains "overlap ok" "$out" '"ok": true'
assert_contains "overlap exit_code" "$out" '"exit_code": 0'
assert_contains "overlap credits_run" "$out" '"credits_run": 0.4'
assert_contains "overlap resumed" "$out" '"resumed": false'
assert_contains "overlap cwd" "$out" "\"cwd\": \"$FIXTURES\""

# --- summary -----------------------------------------------------------------
print -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
