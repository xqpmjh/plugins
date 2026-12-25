#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

DSH_OK="$DATA/dsh-ok.ndjson"

# --- 15. dsh adapter: error event, reason error, no final, nonzero exit ------
DSH_ERR="$TOP/dsh-err.ndjson"
cat > "$DSH_ERR" <<'EOF'
{"type":"session","sessionId":"dsh-err-sess"}
{"type":"error","message":"profile failed to load"}
EOF
out="$(FAKE_DSH_NDJSON_FILE="$DSH_ERR" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-err" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-err" FAKE_DSH_EXIT=1 DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-err" \
  "$RUN" -a dsh -w "$FIXTURES" -- "fail")"
rc=$?
assert_eq "dsh error rc" "$rc" 1
assert_contains "dsh error ok" "$out" '"ok": false'
assert_contains "dsh error msg" "$out" '"error": "profile failed to load"'
assert_contains "dsh error is_error" "$out" '"is_error": true'

DSH_ERR_NOMSG="$TOP/dsh-err-nomsg.ndjson"
cat > "$DSH_ERR_NOMSG" <<'EOF'
{"type":"session","sessionId":"dsh-err-nomsg-sess"}
{"type":"error","code":"E_UNKNOWN"}
{"type":"final","sessionId":"dsh-err-nomsg-sess","reason":{"kind":"completed"},"text":"pong"}
EOF
out="$(FAKE_DSH_NDJSON_FILE="$DSH_ERR_NOMSG" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-err-nomsg" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-err-nomsg" DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-err-nomsg" \
  "$RUN" -a dsh -w "$FIXTURES" -- "fail")"
rc=$?
assert_eq "dsh error no message rc" "$rc" 1
assert_contains "dsh error no message ok" "$out" '"ok": false'
assert_contains "dsh error no message fallback" "$out" '"error": "dsh emitted an error event"'

DSH_REASON_ERR="$TOP/dsh-reason-err.ndjson"
cat > "$DSH_REASON_ERR" <<'EOF'
{"type":"session","sessionId":"dsh-reason-sess"}
{"type":"final","sessionId":"dsh-reason-sess","reason":{"kind":"error","error":{"code":"MODEL_ERROR","message":"model failed"}},"text":""}
EOF
out="$(FAKE_DSH_NDJSON_FILE="$DSH_REASON_ERR" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-rerr" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-rerr" FAKE_DSH_EXIT=1 DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-rerr" \
  "$RUN" -a dsh -w "$FIXTURES" -- "fail")"
rc=$?
assert_eq "dsh reason error rc" "$rc" 1
assert_contains "dsh reason error msg" "$out" '"error": "model failed (code MODEL_ERROR)"'

DSH_NO_FINAL="$TOP/dsh-no-final.ndjson"
print -r -- '{"type":"session","sessionId":"dsh-only-session"}' > "$DSH_NO_FINAL"
out="$(FAKE_DSH_NDJSON_FILE="$DSH_NO_FINAL" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-nofinal" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-nofinal" FAKE_DSH_EXIT=0 DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-nofinal" \
  "$RUN" -a dsh -w "$FIXTURES" -- "no final")"
rc=$?
assert_eq "dsh no final rc" "$rc" 1
assert_contains "dsh no final error" "$out" 'produced no final event'

out="$(FAKE_DSH_NDJSON_FILE="$DSH_OK" FAKE_DSH_ARGS_FILE="$TOP/args-dsh-exit" \
  FAKE_DSH_STDIN_FILE="$TOP/stdin-dsh-exit" FAKE_DSH_EXIT=3 DSH_BIN="$DSH_STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-dsh-exit" \
  "$RUN" -a dsh -w "$FIXTURES" -- "nonzero")"
rc=$?
assert_eq "dsh nonzero rc" "$rc" 1
assert_contains "dsh nonzero error" "$out" '"error": "dsh exited 3"'

finish
