#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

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

finish
