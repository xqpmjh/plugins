#!/bin/zsh
source "${0:A:h:h}/harness.zsh"
setopt no_bg_nice

SUCCESS_JSON="$(fixture qoder-success.json)"

# --- 30. --prompt-file: shell metacharacters and newlines stay verbatim -----
prompt_file="$TOP/prompt-backticks.txt"
cat > "$prompt_file" <<'EOF'
Fix the wrapper for `2026.06-processon-backup/` and $HOME and "quotes" and 'single'
second line: $(echo nope)
EOF
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-pf" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" -a qoder -w "$FIXTURES" -l prompt-file --prompt-file "$prompt_file")"
rc=$?
assert_eq "prompt-file rc" "$rc" 0
assert_contains "prompt-file ok" "$out" '"ok": true'
assert_contains "prompt-file label" "$out" '"label": "prompt-file"'
python3 -I - "$TOP/args-pf" "$prompt_file" <<'PY' && ok || bad "prompt-file argv verbatim"
import sys
args = open(sys.argv[1], encoding="utf-8").read().split("\n")
expected = open(sys.argv[2], encoding="utf-8").read().rstrip("\n")
start = args.index("-p") + 1
end = args.index("-o", start)
got = "\n".join(args[start:end])
assert got == expected, (got, expected)
PY
assert_eq "prompt-file state lines" "$(wc -l < "$TOP/state-pf/runs.jsonl" | tr -d ' ')" "1"

out="$(QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$TOP/no-such-prompt.txt" -w "$FIXTURES" -- 2>&1)"
rc=$?
assert_eq "prompt-file missing rc" "$rc" 2
assert_contains "prompt-file missing msg" "$out" 'cannot read prompt file'

out="$(QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$prompt_file" -w "$FIXTURES" -- "positional" 2>&1)"
rc=$?
assert_eq "prompt-file plus positional rc" "$rc" 2
assert_contains "prompt-file plus positional msg" "$out" 'cannot be combined'

: > "$TOP/empty-prompt.txt"
out="$(QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$TOP/empty-prompt.txt" -w "$FIXTURES" 2>&1)"
rc=$?
assert_eq "prompt-file empty rc" "$rc" 2
assert_contains "prompt-file empty msg" "$out" 'empty prompt'

# --- 31. heartbeat, --status, --watch --------------------------------------
slow_out="$TOP/slow-out.json"
slow_err="$TOP/slow-err.txt"
FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_SLEEP=2.2 FAKE_QODER_ARGS_FILE="$TOP/args-slow" \
  QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" AGENT_DELEGATE_HEARTBEAT_SEC=1 \
  "$RUN" -a qoder -w "$FIXTURES" -l slow-hb -- "slow task" >"$slow_out" 2>"$slow_err" &
run_pid=$!
running_file=""
for i in {1..50}; do
  f=("$TOP/state-slow/running"/*.json(N))
  if (( ${#f} )); then running_file="${f[1]}"; break; fi
  python3 -I -c 'import time; time.sleep(0.1)' 2>/dev/null
done
[[ -n "$running_file" ]] && ok || bad "running state file not created"
status_out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" "$RUN" --status)"
assert_contains "status running line" "$status_out" "running qoder label=slow-hb"
assert_contains "status elapsed" "$status_out" "elapsed="
status_json="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" "$RUN" --status --json)"
python3 -I - "$status_json" <<'PY' && ok || bad "status --json fields"
import json, sys
doc = json.loads(sys.argv[1])
assert len(doc["running"]) == 1, doc
e = doc["running"][0]
assert e["agent"] == "qoder" and e["label"] == "slow-hb" and e["state"] == "running"
assert isinstance(e["elapsed_s"], int) and e["heartbeat_interval_s"] == 1.0
PY
watch_out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" "$RUN" --watch --interval 1)"
watch_rc=$?
assert_eq "watch rc" "$watch_rc" 0
assert_contains "watch running" "$watch_out" "running qoder label=slow-hb"
assert_contains "watch finished" "$watch_out" "finished qoder label=slow-hb"
assert_contains "watch end" "$watch_out" "no running delegations"
wait $run_pid
slow_rc=$?
assert_eq "slow run rc" "$slow_rc" 0
assert_contains "slow run ok" "$(cat "$slow_out")" '"ok": true'
slow_err_text="$(cat "$slow_err")"
assert_contains "heartbeat stderr tick" "$slow_err_text" "agent-run: running qoder (slow-hb)"
assert_contains "finished stderr line" "$slow_err_text" "agent-run: finished qoder (slow-hb)"
left=("$TOP/state-slow/running"/*.json(N))
if (( ${#left} )); then
  bad "running file left behind"
else
  ok
fi

# --- 32. stale running record and action validation -------------------------
mkdir -p "$TOP/state-stale/running"
python3 -I - "$TOP/state-stale/running/dead.json" <<'PY'
import json, sys, time
json.dump({"run_id": "dead-1", "pid": 999999, "agent": "qoder", "label": "dead", "cwd": "/tmp",
           "started_epoch": time.time() - 100, "heartbeat_epoch": time.time() - 60,
           "heartbeat_interval_s": 5}, open(sys.argv[1], "w", encoding="utf-8"))
PY
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-stale" "$RUN" --status)"
assert_contains "stale status" "$out" "stale qoder label=dead"
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-stale" "$RUN" --status --json)"
python3 -I - "$out" <<'PY' && ok || bad "stale status json"
import json, sys
doc = json.loads(sys.argv[1])
assert doc["running"][0]["state"] == "stale"
PY
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-stale" "$RUN" --watch --interval 1)"
assert_contains "stale watch record" "$out" "stale record:"
assert_contains "stale watch exit" "$out" "no running delegations"
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/empty-state" "$RUN" --status)"
assert_eq "status empty" "$out" "no running delegations"

out="$("$RUN" --watch --interval 0 2>&1)"
rc=$?
assert_eq "watch bad interval rc" "$rc" 2
assert_contains "watch bad interval msg" "$out" '--interval needs a positive integer'
out="$("$RUN" --status --watch 2>&1)"
rc=$?
assert_eq "status+watch rc" "$rc" 2
assert_contains "status+watch msg" "$out" 'choose one of --status or --watch'

finish
