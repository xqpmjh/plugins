#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

SUCCESS_JSON="$(fixture qoder-success.json)"

# --- 4. successful run with defaults ----------------------------------------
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

[[ ! -e "$TOP/state-ok/sessions" ]] && ok || bad "no -k should not create session state"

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

finish
