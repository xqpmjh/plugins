#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 43. opencode adapter: dry-run, list-models, option validation -----------
out="$(FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-dry" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-dry" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-oc-dry" \
  "$RUN" -a opencode --dry-run -w "$FIXTURES" -- "只回答 pong")"
rc=$?
assert_eq "oc dry rc" "$rc" 0
assert_contains "oc dry flag" "$out" '"dry_run": true'
assert_contains "oc dry agent" "$out" '"agent": "opencode"'
assert_contains "oc dry cwd" "$out" "\"cwd\": \"$FIXTURES\""
assert_contains "oc dry stdin prompt" "$out" '"stdin": "只回答 pong"'
assert_contains "oc dry default model" "$out" '"model": "opencode/deepseek-v4.1-flash-free"'
assert_contains "oc dry permission" "$out" '"permission_mode": "plan"'
assert_contains "oc dry run arg" "$out" '"run"'
assert_contains "oc dry format arg" "$out" '"--format"'
assert_contains "oc dry json arg" "$out" '"json"'
assert_contains "oc dry agent arg" "$out" '"--agent"'
assert_contains "oc dry agent value" "$out" '"plan"'
assert_contains "oc dry model arg" "$out" '"--model"'
assert_contains "oc dry model value" "$out" '"opencode/deepseek-v4.1-flash-free"'
assert_contains "oc dry fallback list" "$out" '"fallback_models": ['
assert_contains "oc dry fallback zen value" "$out" '"opencode/mimo-v2.6-flash-free"'
assert_contains "oc dry fallback value" "$out" '"openrouter/z-ai/glm-5.3:free"'
python3 -I - "$out" <<'PY' && ok || bad "oc dry fallback order"
import json, sys
doc = json.loads(sys.argv[1])
assert doc.get("fallback_models") == [
    "opencode/mimo-v2.6-flash-free",
    "openrouter/z-ai/glm-5.3:free",
], doc.get("fallback_models")
PY
[[ ! -e "$TOP/args-oc-dry" && ! -e "$TOP/state-oc-dry/runs.jsonl" ]] && ok || bad "oc dry-run invoked CLI or wrote state"

out="$(FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-models" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-models" \
  FAKE_OPENCODE_MODELS=$'openai/gpt-5.4\nopencode/deepseek-v4.1-flash-free' \
  OPENCODE_BIN="$OPENCODE_STUB" "$RUN" -a opencode --list-models)"
rc=$?
assert_eq "oc list-models rc" "$rc" 0
assert_contains "oc list-models openai" "$out" "openai/gpt-5.4"
assert_contains "oc list-models free" "$out" "opencode/deepseek-v4.1-flash-free"
args="$(cat "$TOP/args-oc-models")"
has_line "oc list-models cmd" "models"

out="$(FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-mr" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-mr" \
  OPENCODE_BIN="$OPENCODE_STUB" \
  "$RUN" -a opencode --dry-run -m openai/gpt-5.4 -P build -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "oc overrides dry rc" "$rc" 0
assert_contains "oc overrides model" "$out" '"model": "openai/gpt-5.4"'
assert_contains "oc overrides model arg" "$out" '"--model"'
assert_contains "oc overrides model value" "$out" '"openai/gpt-5.4"'
assert_contains "oc overrides permission" "$out" '"permission_mode": "build"'
assert_contains "oc overrides agent value" "$out" '"build"'
assert_contains "oc overrides no fallback" "$out" '"fallback_models": []'

out="$(FAKE_OPENCODE_ARGS_FILE="$TOP/args-oc-auto" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-oc-auto" \
  OPENCODE_BIN="$OPENCODE_STUB" \
  "$RUN" -a opencode --dry-run -P auto -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "oc auto rc" "$rc" 0
assert_contains "oc auto permission" "$out" '"permission_mode": "auto"'
assert_contains "oc auto arg" "$out" '"--auto"'
assert_contains "oc auto agent" "$out" '"build"'

out="$(OPENCODE_BIN="$OPENCODE_STUB" "$RUN" -a opencode --dry-run -P workspace-write -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "oc bad perm rc" "$rc" 2
assert_contains "oc bad perm msg" "$out" "permission mode 'workspace-write' is not allowed for opencode"

out="$(OPENCODE_BIN="$OPENCODE_STUB" "$RUN" -a opencode --dry-run -r high -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "oc effort unsupported rc" "$rc" 1
assert_contains "oc effort unsupported msg" "$out" "does not support -r"

out="$(OPENCODE_BIN="$OPENCODE_STUB" "$RUN" -a opencode --dry-run -t 5 -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "oc max turns unsupported rc" "$rc" 1
assert_contains "oc max turns unsupported msg" "$out" "does not support -t"

out="$(OPENCODE_BIN="$TOP/no-such-opencode" "$RUN" -a opencode --list-models 2>&1)"
rc=$?
assert_eq "oc list-models missing bin rc" "$rc" 127
assert_contains "oc list-models missing bin msg" "$out" 'opencode CLI not found'

out="$(OPENCODE_BIN="$TOP/no-such-opencode" "$RUN" -a opencode --dry-run -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "oc missing bin rc" "$rc" 1
assert_contains "oc missing bin error" "$out" 'opencode CLI not found'

finish
