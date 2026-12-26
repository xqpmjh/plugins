#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 20. doubao adapter: dry-run, list-models, option validation -------------
out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-dry" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-dry" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-dry" \
  "$RUN" -a doubao --dry-run -w "$FIXTURES" -- "只回答 pong")"
rc=$?
assert_eq "doubao dry rc" "$rc" 0
assert_contains "doubao dry flag" "$out" '"dry_run": true'
assert_contains "doubao dry agent" "$out" '"agent": "doubao"'
assert_contains "doubao dry cwd" "$out" "\"cwd\": \"$FIXTURES\""
assert_contains "doubao dry -C" "$out" '"-C"'
assert_contains "doubao dry stdin prompt" "$out" '"stdin": "只回答 pong"'
assert_contains "doubao dry default model" "$out" '"model": "person-deepseek-v4-1-flash-261017"'
assert_contains "doubao dry default effort" "$out" '"reasoning_effort": "high"'
assert_contains "doubao dry model arg" "$out" '"--model"'
assert_contains "doubao dry effort arg" "$out" '"--effort"'
assert_contains "doubao dry permission" "$out" '"permission_mode": "ask_risky"'
assert_contains "doubao dry format" "$out" '"--output-format"'
assert_contains "doubao dry json" "$out" '"json"'
[[ ! -e "$TOP/args-doubao-dry" && ! -e "$TOP/state-doubao-dry/runs.jsonl" ]] && ok || bad "doubao dry-run invoked CLI or wrote state"

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-models" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-models" \
  FAKE_DOUBAO_MODELS="$(fixture doubao-models.json)" DOUBAO_BIN="$DOUBAO_STUB" \
  "$RUN" -a doubao --list-models)"
rc=$?
assert_eq "doubao list-models rc" "$rc" 0
assert_contains "doubao list-models id" "$out" "person-deepseek-v4-1-flash-261017"
assert_contains "doubao list-models default" "$out" "DeepSeek V4.1 Flash (default)"
assert_contains "doubao list-models efforts" "$out" "efforts: low,medium,high,xhigh,max"
args="$(cat "$TOP/args-doubao-models")"
has_line "doubao list-models cmd" "model"
has_line "doubao list-models list" "list"
has_line "doubao list-models json" "--json"

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-models-tail" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-models-tail" \
  FAKE_DOUBAO_MODELS="$(fixture doubao-models.json)
{\"type\":\"diagnostic\",\"note\":\"trailing\"}" DOUBAO_BIN="$DOUBAO_STUB" \
  "$RUN" -a doubao --list-models)"
rc=$?
assert_eq "doubao list-models trailing json rc" "$rc" 0
assert_contains "doubao list-models trailing json id" "$out" "person-deepseek-v4-1-flash-261017"

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-models-err" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-models-err" \
  FAKE_DOUBAO_MODELS='{"ok":false,"errors":["login_required: 请先登录"],"code":"login_required"}' \
  FAKE_DOUBAO_EXIT=4 DOUBAO_BIN="$DOUBAO_STUB" \
  "$RUN" -a doubao --list-models 2>&1)"
rc=$?
assert_eq "doubao list-models error rc" "$rc" 1
assert_contains "doubao list-models error msg" "$out" 'login_required'

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-models-err2" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-models-err2" \
  FAKE_DOUBAO_MODELS='{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["login_required: 请先登录"],"error":{"code":"login_required"}}' \
  FAKE_DOUBAO_EXIT=4 DOUBAO_BIN="$DOUBAO_STUB" \
  "$RUN" -a doubao --list-models 2>&1)"
rc=$?
assert_eq "doubao list-models result error rc" "$rc" 1
assert_contains "doubao list-models result error msg" "$out" 'login_required'

out="$(DOUBAO_BIN="$TOP/no-such-doubao" "$RUN" -a doubao --list-models 2>&1)"
rc=$?
assert_eq "doubao list-models missing bin rc" "$rc" 127
assert_contains "doubao list-models missing bin msg" "$out" 'doubao CLI not found'

out="$(DOUBAO_BIN="$TOP/no-such-doubao" "$RUN" -a doubao --dry-run -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "doubao missing bin rc" "$rc" 1
assert_contains "doubao missing bin error" "$out" 'doubao CLI not found'

out="$(cd "$TOP" && FAKE_DOUBAO_JSON="$(fixture doubao-success.json)" \
  FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-rel" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-rel" \
  DOUBAO_BIN=./fake-doubao AGENT_DELEGATE_STATE_DIR="$TOP/state-doubao-rel" \
  "$RUN" -a doubao -w "$FIXTURES" -- "relative bin")"
rc=$?
assert_eq "doubao relative bin rc" "$rc" 0
assert_contains "doubao relative bin ok" "$out" '"ok": true'

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-mr" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-mr" \
  DOUBAO_BIN="$DOUBAO_STUB" \
  "$RUN" -a doubao --dry-run -m doubao-pro -r low -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "doubao overrides dry rc" "$rc" 0
assert_contains "doubao overrides model" "$out" '"model": "doubao-pro"'
assert_contains "doubao overrides effort" "$out" '"reasoning_effort": "low"'
assert_contains "doubao overrides model arg" "$out" '"--model"'
assert_contains "doubao overrides model value" "$out" '"doubao-pro"'
assert_contains "doubao overrides effort arg" "$out" '"--effort"'
assert_contains "doubao overrides effort value" "$out" '"low"'

out="$(DOUBAO_BIN="$DOUBAO_STUB" "$RUN" -a doubao --dry-run -t 5 -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "doubao unsupported -t rc" "$rc" 1
assert_contains "doubao unsupported -t msg" "$out" 'does not support -t'

out="$(DOUBAO_BIN="$DOUBAO_STUB" "$RUN" -a doubao --dry-run -P ask_always -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "doubao ask_always perm rc" "$rc" 2
assert_contains "doubao ask_always perm msg" "$out" "permission mode 'ask_always' is not allowed for doubao"

out="$(FAKE_DOUBAO_ARGS_FILE="$TOP/args-doubao-perm" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-doubao-perm" \
  DOUBAO_BIN="$DOUBAO_STUB" \
  "$RUN" -a doubao --dry-run -P always_allow -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "doubao always_allow rc" "$rc" 0
assert_contains "doubao always_allow perm" "$out" '"permission_mode": "always_allow"'
assert_contains "doubao always_allow arg" "$out" '"--permission-mode"'
assert_contains "doubao always_allow value" "$out" '"always_allow"'

finish
