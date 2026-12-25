#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

OVERLAP_JSON="$(fixture qoder-overlap.json)"

# --- 14. adapter JSON cannot override runner metadata ------------------------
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

finish
