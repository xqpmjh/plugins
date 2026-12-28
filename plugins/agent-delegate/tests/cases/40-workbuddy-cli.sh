#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

WB_OK="$(fixture workbuddy-success.json)"

# --- 40. workbuddy adapter: dry-run, list-models, option validation ----------
out="$(FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-dry" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-dry" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-dry" \
  "$RUN" -a workbuddy --dry-run -w "$FIXTURES" -- "只回答 pong")"
rc=$?
assert_eq "wb dry rc" "$rc" 0
assert_contains "wb dry flag" "$out" '"dry_run": true'
assert_contains "wb dry agent" "$out" '"agent": "workbuddy"'
assert_contains "wb dry cwd" "$out" "\"cwd\": \"$FIXTURES\""
assert_contains "wb dry base url" "$out" '"base_url": "https://www.codebuddy.cn/v2"'
assert_contains "wb dry stdin prompt" "$out" '"stdin": "只回答 pong"'
assert_contains "wb dry default model" "$out" '"model": "hy4.1-flash"'
assert_contains "wb dry default effort" "$out" '"reasoning_effort": "high"'
assert_contains "wb dry model arg" "$out" '"--model"'
assert_contains "wb dry effort arg" "$out" '"--effort"'
assert_contains "wb dry permission" "$out" '"permission_mode": "dont_ask"'
assert_contains "wb dry permission arg" "$out" '"--permission-mode"'
assert_contains "wb dry permission value" "$out" '"dontAsk"'
assert_contains "wb dry format" "$out" '"--output-format"'
assert_contains "wb dry json" "$out" '"json"'
[[ ! -e "$TOP/args-wb-dry" && ! -e "$TOP/state-wb-dry/runs.jsonl" ]] && ok || bad "wb dry-run invoked CLI or wrote state"

out="$(FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-models" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-models" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" "$RUN" -a workbuddy --list-models)"
rc=$?
assert_eq "wb list-models rc" "$rc" 0
assert_contains "wb list-models hy" "$out" "hy4.1-flash"
assert_contains "wb list-models deepseek" "$out" "deepseek-v4.1-flash"
args="$(cat "$TOP/args-wb-models")"
has_line "wb list-models cmd" "--help"

ALT_HELP="$(printf '%s\n' '  --model <name>  Choose the model.' '  Currently supported models:' '    (hy4.1-flash, deepseek-v4.1-flash)')"
out="$(FAKE_CODEBUDDY_HELP="$ALT_HELP" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-models-alt" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-models-alt" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" "$RUN" -a workbuddy --list-models 2>&1)"
rc=$?
assert_eq "wb list-models alt format rc" "$rc" 0
assert_contains "wb list-models alt format hy" "$out" "hy4.1-flash"
assert_contains "wb list-models alt format deepseek" "$out" "deepseek-v4.1-flash"

PLAIN_HELP="  --model <name>  Choose the model. Currently supported: hy4.1-flash, deepseek-v4-pro."
out="$(FAKE_CODEBUDDY_HELP="$PLAIN_HELP" FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-models-plain" \
  FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-models-plain" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" "$RUN" -a workbuddy --list-models 2>&1)"
rc=$?
assert_eq "wb list-models plain format rc" "$rc" 0
assert_contains "wb list-models plain format hy" "$out" "hy4.1-flash"
assert_contains "wb list-models plain format deepseek" "$out" "deepseek-v4-pro"

out="$(FAKE_CODEBUDDY_HELP="  --model <name>  no model list here" \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-models-bad" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-models-bad" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" "$RUN" -a workbuddy --list-models 2>&1)"
rc=$?
assert_eq "wb list-models unreadable help rc" "$rc" 1
assert_contains "wb list-models unreadable help msg" "$out" "could not read the model list"

out="$(FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-models-err" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-models-err" \
  FAKE_CODEBUDDY_EXIT=2 CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  "$RUN" -a workbuddy --list-models 2>&1)"
rc=$?
assert_eq "wb list-models error rc" "$rc" 1
assert_contains "wb list-models error msg" "$out" 'codebuddy --help exited 2'

out="$(CODEBUDDY_BIN="$TOP/no-such-codebuddy" "$RUN" -a workbuddy --list-models 2>&1)"
rc=$?
assert_eq "wb list-models missing bin rc" "$rc" 127
assert_contains "wb list-models missing bin msg" "$out" 'codebuddy CLI not found'

out="$(CODEBUDDY_BIN="$TOP/no-such-codebuddy" "$RUN" -a workbuddy --dry-run -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "wb missing bin rc" "$rc" 1
assert_contains "wb missing bin error" "$out" 'codebuddy CLI not found'

out="$(cd "$TOP" && FAKE_CODEBUDDY_JSON="$WB_OK" \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-rel" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-rel" \
  FAKE_CODEBUDDY_BASE_URL_FILE="$TOP/baseurl-wb-rel" \
  CODEBUDDY_BIN=./fake-codebuddy AGENT_DELEGATE_STATE_DIR="$TOP/state-wb-rel" \
  "$RUN" -a workbuddy -w "$FIXTURES" -- "relative bin")"
rc=$?
assert_eq "wb relative bin rc" "$rc" 0
assert_contains "wb relative bin ok" "$out" '"ok": true'

out="$(FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-mr" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-mr" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  "$RUN" -a workbuddy --dry-run -m deepseek-v4.1-flash -r low -t 5 -P accept_edits -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "wb overrides dry rc" "$rc" 0
assert_contains "wb overrides model" "$out" '"model": "deepseek-v4.1-flash"'
assert_contains "wb overrides effort" "$out" '"reasoning_effort": "low"'
assert_contains "wb overrides permission" "$out" '"permission_mode": "accept_edits"'
assert_contains "wb overrides model arg" "$out" '"--model"'
assert_contains "wb overrides model value" "$out" '"deepseek-v4.1-flash"'
assert_contains "wb overrides effort arg" "$out" '"--effort"'
assert_contains "wb overrides effort value" "$out" '"low"'
assert_contains "wb overrides permission arg" "$out" '"acceptEdits"'
assert_contains "wb overrides max turns" "$out" '"--max-turns"'
assert_contains "wb overrides max turns value" "$out" '"5"'

out="$(FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-wb-always" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-wb-always" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" \
  "$RUN" -a workbuddy --dry-run -P always_allow -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "wb always_allow rc" "$rc" 0
assert_contains "wb always_allow perm" "$out" '"permission_mode": "always_allow"'
assert_contains "wb always_allow arg" "$out" '"--dangerously-skip-permissions"'
[[ "$out" != *'"--permission-mode"'* ]] && ok || bad "wb always_allow unexpected --permission-mode"

out="$(CODEBUDDY_BIN="$CODEBUDDY_STUB" "$RUN" -a workbuddy --dry-run -P workspace-write -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "wb bad perm rc" "$rc" 2
assert_contains "wb bad perm msg" "$out" "permission mode 'workspace-write' is not allowed for workbuddy"

finish
