#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 15. dsh adapter: dry-run, list-models, option validation ----------------
out="$(FAKE_DSH_ARGS_FILE="$TOP/args-dsh-dry" FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-dry" \
  DSH_BIN="$DSH_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-dry" \
  "$RUN" -a dsh --dry-run -w "$FIXTURES" -- "只回答 pong")"
rc=$?
assert_eq "dsh dry rc" "$rc" 0
assert_contains "dsh dry flag" "$out" '"dry_run": true'
assert_contains "dsh dry profile" "$out" '"--profile"'
assert_contains "dsh dry json" "$out" '"--json"'
assert_contains "dsh dry perm" "$out" '"workspace-write"'
assert_contains "dsh dry approval" "$out" '"--approval-policy"'
assert_contains "dsh dry stdin" "$out" '"stdin": "只回答 pong"'
[[ ! -e "$TOP/args-dsh-dry" && ! -e "$TOP/state-dsh-dry/runs.jsonl" ]] && ok || bad "dsh dry-run invoked CLI or wrote state"

if command -v node >/dev/null 2>&1; then
  out="$(QWENWORK_SITE=cn QWENWORK_CREDENTIAL_FILE="$TOP/no-qwenwork-cred.json" \
    QWENWORK_INTL_CREDENTIAL_FILE="$TOP/no-qwenwork-cred-intl.json" \
    "$RUN" -a dsh --list-models 2>&1)"
  rc=$?
  assert_eq "dsh list-models signed-out rc" "$rc" 1
  assert_contains "dsh list-models signed-out msg" "$out" 'not signed in for QwenWork'
  out="$(QWENWORK_SITE=intl QWENWORK_CREDENTIAL_FILE="$TOP/no-qwenwork-cred.json" \
    QWENWORK_INTL_CREDENTIAL_FILE="$TOP/no-qwenwork-cred-intl.json" \
    "$RUN" -a dsh --list-models 2>&1)"
  rc=$?
  assert_eq "dsh list-models intl signed-out rc" "$rc" 1
  assert_contains "dsh list-models intl signed-out msg" "$out" 'not signed in for QwenWork Global'
  out="$(QWENWORK_SITE=cn QWENWORK_CREDENTIAL_FILE="$TOP/no-qwenwork-cred.json" \
    QWENWORK_INTL_CREDENTIAL_FILE="$TOP/no-qwenwork-cred-intl.json" \
    node "$PLUGIN/scripts/qwenwork-models.mjs" --site nope 2>&1)"
  rc=$?
  assert_eq "qwenwork-models bad site rc" "$rc" 1
  assert_contains "qwenwork-models bad site msg" "$out" 'unknown site'
  printf '{not-json sentinel-cred\n' > "$TOP/cred-bad.json"
  out="$(QWENWORK_SITE=cn QWENWORK_CREDENTIAL_FILE="$TOP/cred-bad.json" \
    QWENWORK_INTL_CREDENTIAL_FILE="$TOP/cred-bad.json" \
    node "$PLUGIN/scripts/qwenwork-models.mjs" 2>&1)"
  rc=$?
  assert_eq "qwenwork-models invalid json rc" "$rc" 1
  assert_contains "qwenwork-models invalid json msg" "$out" 'SCHEMA_INVALID: 本机凭据文件不是合法 JSON'
  [[ "$out" != *sentinel-cred* ]] && ok || bad "qwenwork-models invalid json leaked content"
  printf '{"token":""}\n' > "$TOP/cred-no-token.json"
  out="$(QWENWORK_SITE=cn QWENWORK_CREDENTIAL_FILE="$TOP/cred-no-token.json" \
    QWENWORK_INTL_CREDENTIAL_FILE="$TOP/cred-no-token.json" \
    node "$PLUGIN/scripts/qwenwork-models.mjs" 2>&1)"
  rc=$?
  assert_eq "qwenwork-models missing token rc" "$rc" 1
  assert_contains "qwenwork-models missing token msg" "$out" 'SCHEMA_INVALID: 凭据缺少 token 字段'
fi

out="$(DSH_BIN="$TOP/no-such-dsh" "$RUN" -a dsh --dry-run -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "dsh missing bin rc" "$rc" 1
assert_contains "dsh missing bin error" "$out" 'dsh not found'

out="$(cd "$TOP" && FAKE_DSH_NDJSON_FILE="$DATA/dsh-ok.ndjson" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-rel" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-rel" DSH_BIN=./fake-dsh \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-rel" \
  "$RUN" -a dsh -w "$FIXTURES" -- "relative bin")"
rc=$?
assert_eq "dsh relative bin rc" "$rc" 0
assert_contains "dsh relative bin ok" "$out" '"ok": true'

out="$(DSH_BIN="$DSH_STUB" "$RUN" -a dsh --dry-run -m foo -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "dsh unsupported -m rc" "$rc" 1
assert_contains "dsh unsupported -m msg" "$out" 'does not support -m'
out="$(DSH_BIN="$DSH_STUB" "$RUN" -a dsh --dry-run -r high -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "dsh unsupported -r rc" "$rc" 1
assert_contains "dsh unsupported -r msg" "$out" 'does not support -r'
out="$(DSH_BIN="$DSH_STUB" "$RUN" -a dsh --dry-run -t 5 -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "dsh unsupported -t rc" "$rc" 1
assert_contains "dsh unsupported -t msg" "$out" 'does not support -t'

out="$(DSH_BIN="$DSH_STUB" "$RUN" -a dsh --dry-run -P danger-full-access -w "$FIXTURES" -- "x" 2>&1)"
rc=$?
assert_eq "dsh danger perm rc" "$rc" 2
assert_contains "dsh danger perm msg" "$out" "permission mode 'danger-full-access' is not allowed for dsh"
out="$(DSH_BIN="$DSH_STUB" "$RUN" -a dsh --dry-run -P read-only -w "$FIXTURES" -- "x")"
rc=$?
assert_eq "dsh read-only rc" "$rc" 0
assert_contains "dsh read-only perm" "$out" '"permission_mode": "read-only"'

finish
