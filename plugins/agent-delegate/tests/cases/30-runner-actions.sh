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

out="$(QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "" -w "$FIXTURES" -- "positional" 2>&1)"
rc=$?
assert_eq "prompt-file empty path rc" "$rc" 2
assert_contains "prompt-file empty path msg" "$out" 'cannot read prompt file'

mkdir -p "$TOP/alt-tmp"
printf 'outside prompt\n' > "$TOP/outside-root.txt"
out="$(TMPDIR="$TOP/alt-tmp" QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$TOP/outside-root.txt" -w "$FIXTURES" 2>&1)"
rc=$?
assert_eq "prompt-file outside roots rc" "$rc" 2
assert_contains "prompt-file outside roots msg" "$out" 'must be a readable regular file owned by you under the working directory'

ln -s "$TOP/outside-root.txt" "$TOP/alt-tmp/link-prompt.txt"
out="$(TMPDIR="$TOP/alt-tmp" QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$TOP/alt-tmp/link-prompt.txt" -w "$FIXTURES" 2>&1)"
rc=$?
assert_eq "prompt-file symlink escape rc" "$rc" 2
assert_contains "prompt-file symlink escape msg" "$out" 'must be a readable regular file owned by you'

mkdir -p "$TOP/claude-tmp"
printf 'claude sandbox prompt\n' > "$TOP/claude-tmp/sandbox-prompt.txt"
out="$(TMPDIR="$TOP/alt-tmp" CLAUDE_CODE_TMPDIR="$TOP/claude-tmp" FAKE_QODER_JSON="$SUCCESS_JSON" \
  FAKE_QODER_ARGS_FILE="$TOP/args-claude-tmp" QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" -a qoder -w "$FIXTURES" --prompt-file "$TOP/claude-tmp/sandbox-prompt.txt")"
rc=$?
assert_eq "prompt-file CLAUDE_CODE_TMPDIR rc" "$rc" 0
assert_contains "prompt-file CLAUDE_CODE_TMPDIR ok" "$out" '"ok": true'

out="$(TMPDIR="$TOP/alt-tmp" CLAUDE_TMPDIR="$TOP/claude-tmp" FAKE_QODER_JSON="$SUCCESS_JSON" \
  FAKE_QODER_ARGS_FILE="$TOP/args-claude-tmp2" QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" -a qoder -w "$FIXTURES" --prompt-file "$TOP/claude-tmp/sandbox-prompt.txt")"
rc=$?
assert_eq "prompt-file CLAUDE_TMPDIR rc" "$rc" 0
assert_contains "prompt-file CLAUDE_TMPDIR ok" "$out" '"ok": true'

ln -s "$TOP/outside-root.txt" "$TOP/claude-tmp/link-escape.txt"
out="$(TMPDIR="$TOP/alt-tmp" CLAUDE_CODE_TMPDIR="$TOP/claude-tmp" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$TOP/claude-tmp/link-escape.txt" -w "$FIXTURES" 2>&1)"
rc=$?
assert_eq "prompt-file CLAUDE_CODE_TMPDIR symlink escape rc" "$rc" 2
assert_contains "prompt-file CLAUDE_CODE_TMPDIR symlink escape msg" "$out" 'must be a readable regular file owned by you'

printf 'invocation cwd prompt\n' > "$TOP/cwd-root-prompt.txt"
out="$(cd "$TOP" && TMPDIR="$TOP/alt-tmp" FAKE_QODER_JSON="$SUCCESS_JSON" \
  FAKE_QODER_ARGS_FILE="$TOP/args-cwd" QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" -a qoder -w "$FIXTURES" --prompt-file "$TOP/cwd-root-prompt.txt")"
rc=$?
assert_eq "prompt-file invocation cwd rc" "$rc" 0
assert_contains "prompt-file invocation cwd ok" "$out" '"ok": true'

head -c 4194305 /dev/zero > "$TOP/oversize-prompt.txt"
out="$(QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-pf" \
  "$RUN" --prompt-file "$TOP/oversize-prompt.txt" -w "$FIXTURES" 2>&1)"
rc=$?
assert_eq "prompt-file oversize rc" "$rc" 2
assert_contains "prompt-file oversize msg" "$out" 'max 4 MiB'

python3 -I - "$PLUGIN/scripts/agent_state_running.py" "$TOP" <<'PY' && ok || bad "agent-state tightens owned parent dirs and strips control chars"
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("agent_state", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
d = os.path.join(sys.argv[2], "existing-parent")
os.makedirs(d)
os.chmod(d, 0o755)
m.write_json_0600(os.path.join(d, "x.json"), {"a": 1})
assert (os.stat(d).st_mode & 0o777) == 0o700, oct(os.stat(d).st_mode & 0o777)
assert (os.stat(os.path.join(d, "x.json")).st_mode & 0o777) == 0o600
assert m.clean_text("a\nb\tc\x1b") == "a b c "
loose = os.path.join(sys.argv[2], "loose-parent")
os.makedirs(loose)
os.chmod(loose, 0o777)
m.write_json_0600(os.path.join(loose, "y.json"), {"b": 2})
assert (os.stat(loose).st_mode & 0o777) == 0o700, oct(os.stat(loose).st_mode & 0o777)
PY

# --- 31. heartbeat, --status, --watch --------------------------------------
slow_out="$TOP/slow-out.json"
slow_err="$TOP/slow-err.txt"
FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_SLEEP=2.2 FAKE_QODER_ARGS_FILE="$TOP/args-slow" \
  QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" \
  AGENT_DELEGATE_RUNNING_DIR="$TOP/state-slow/running" AGENT_DELEGATE_HEARTBEAT_SEC=1 \
  "$RUN" -a qoder -w "$FIXTURES" -l slow-hb -- "slow task" >"$slow_out" 2>"$slow_err" &
run_pid=$!
running_file=""
for i in {1..50}; do
  f=("$TOP/state-slow/running"/*.json(N))
  if (( ${#f} )); then running_file="${f[1]}"; break; fi
  python3 -I -c 'import time; time.sleep(0.1)' 2>/dev/null
done
[[ -n "$running_file" ]] && ok || bad "running state file not created"
status_out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" AGENT_DELEGATE_RUNNING_DIR="$TOP/state-slow/running" "$RUN" --status)"
assert_contains "status running line" "$status_out" "running qoder label=slow-hb"
assert_contains "status elapsed" "$status_out" "elapsed="
status_json="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" AGENT_DELEGATE_RUNNING_DIR="$TOP/state-slow/running" "$RUN" --status --json)"
python3 -I - "$status_json" <<'PY' && ok || bad "status --json fields"
import json, sys
doc = json.loads(sys.argv[1])
assert len(doc["running"]) == 1, doc
e = doc["running"][0]
assert e["agent"] == "qoder" and e["label"] == "slow-hb" and e["state"] == "running"
assert isinstance(e["elapsed_s"], int) and e["heartbeat_interval_s"] == 1.0
PY
watch_out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-slow" AGENT_DELEGATE_RUNNING_DIR="$TOP/state-slow/running" "$RUN" --watch --interval 1)"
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
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-stale" AGENT_DELEGATE_RUNNING_DIR="$TOP/state-stale/running" "$RUN" --status)"
assert_contains "stale status" "$out" "stale qoder label=dead"
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-stale" AGENT_DELEGATE_RUNNING_DIR="$TOP/state-stale/running" "$RUN" --status --json)"
python3 -I - "$out" <<'PY' && ok || bad "stale status json"
import json, sys
doc = json.loads(sys.argv[1])
assert all(e["state"] == "stale" for e in doc["running"]), doc
PY
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/state-stale" AGENT_DELEGATE_RUNNING_DIR="$TOP/state-stale/running" "$RUN" --watch --interval 1)"
assert_contains "stale watch record" "$out" "stale record:"
assert_contains "stale watch exit" "$out" "no running delegations"
out="$(AGENT_DELEGATE_STATE_DIR="$TOP/empty-state" AGENT_DELEGATE_RUNNING_DIR="$TOP/empty-state/running" "$RUN" --status)"
assert_eq "status empty" "$out" "no running delegations"

out="$("$RUN" --watch --interval 0 2>&1)"
rc=$?
assert_eq "watch bad interval rc" "$rc" 2
assert_contains "watch bad interval msg" "$out" '--interval needs a positive integer'
out="$("$RUN" --status --watch 2>&1)"
rc=$?
assert_eq "status+watch rc" "$rc" 2
assert_contains "status+watch msg" "$out" 'choose one of --status or --watch'

# --- 33. default running dir is per-user; ledger keeps run_id/session metadata
FAKE2="$TOP/fake-plugin-default"
mkdir -p "$FAKE2/scripts/adapters" "$TOP/cfg" "$TOP/home"
cp "$RUN" "$PLUGIN/scripts/agent_run_helper.py" "$PLUGIN/scripts/agent-state.py" "$PLUGIN/scripts/agent_state_running.py" "$PLUGIN/scripts/agent_state_credits.py" "$FAKE2/scripts/"
cp "$PLUGIN/scripts/adapters/qoder.sh" "$FAKE2/scripts/adapters/"
chmod +x "$FAKE2/scripts/agent-run"
slow2_out="$TOP/slow2-out.json"
env -u AGENT_DELEGATE_STATE_DIR HOME="$TOP/home" CLAUDE_CONFIG_DIR="$TOP/cfg" \
  CLAUDE_CODE_SESSION_ID="sess-test-1" AGENT_DELEGATE_HEARTBEAT_SEC=1 \
  FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_SLEEP=1.4 FAKE_QODER_ARGS_FILE="$TOP/args-slow2" \
  QODERCLICN_BIN="$STUB" "$FAKE2/scripts/agent-run" -a qoder -w "$FIXTURES" -l default-run -- "slow" \
  >"$slow2_out" 2>"$TOP/slow2-err.txt" &
run_pid=$!
running2=""
for i in {1..50}; do
  f=("$TOP/cfg/agent-delegate/running"/*.json(N))
  if (( ${#f} )); then running2="${f[1]}"; break; fi
  python3 -I -c 'import time; time.sleep(0.1)' 2>/dev/null
done
[[ -n "$running2" ]] && ok || bad "canonical running dir record not created"
if [[ -n "$running2" ]]; then
  python3 -I - "$running2" "$FAKE2/state" <<'PYREC' && ok || bad "running record metadata"
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["caller_session"] == "sess-test-1", doc
assert doc["state_dir"].endswith("/fake-plugin-default/state"), (doc, sys.argv[2])
assert doc["model"] == "DeepSeek-Flash", doc
assert doc["effort"] == "high" and doc["permission_mode"] == "accept_edits", doc
assert doc["run_id"] == sys.argv[1].rsplit("/", 1)[-1][:-len(".json")], doc
PYREC
  status2="$(env -u AGENT_DELEGATE_STATE_DIR -u AGENT_DELEGATE_RUNNING_DIR HOME="$TOP/home" CLAUDE_CONFIG_DIR="$TOP/cfg" \
    "$FAKE2/scripts/agent-run" --status)"
  assert_contains "canonical status sees run" "$status2" "running qoder label=default-run"
fi
wait $run_pid
rc=$?
assert_eq "default running dir run rc" "$rc" 0
python3 -I - "$FAKE2/state/runs.jsonl" "$TOP/cfg/agent-delegate/running" <<'PYLED' && ok || bad "ledger run_id and canonical cleanup"
import json, os, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").read().splitlines()[-1])
assert rec["ok"] is True and rec["run_id"].startswith("qoder-"), rec
assert os.listdir(sys.argv[2]) == [], os.listdir(sys.argv[2])
PYLED
out="$(env -u AGENT_DELEGATE_STATE_DIR HOME="$TOP/home" CLAUDE_CONFIG_DIR="$TOP/cfg" \
  AGENT_DELEGATE_RUNNING_DIR="$TOP/custom-running" AGENT_DELEGATE_HEARTBEAT_SEC=0 \
  "$FAKE2/scripts/agent-run" --status)"
assert_eq "custom running dir status" "$out" "no running delegations"

# state override alone keeps running records in the canonical per-user dir, not <state>/running
FAKE3="$TOP/fake-plugin-state-override"
mkdir -p "$FAKE3/scripts/adapters"
cp "$RUN" "$PLUGIN/scripts/agent_run_helper.py" "$PLUGIN/scripts/agent-state.py" "$PLUGIN/scripts/agent_state_running.py" "$PLUGIN/scripts/agent_state_credits.py" "$FAKE3/scripts/"
cp "$PLUGIN/scripts/adapters/qoder.sh" "$FAKE3/scripts/adapters/"
chmod +x "$FAKE3/scripts/agent-run"
env -u AGENT_DELEGATE_RUNNING_DIR HOME="$TOP/home" CLAUDE_CONFIG_DIR="$TOP/cfg" \
  AGENT_DELEGATE_STATE_DIR="$TOP/state-override" CLAUDE_CODE_SESSION_ID="sess-test-2" \
  AGENT_DELEGATE_HEARTBEAT_SEC=1 FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_SLEEP=1.2 \
  FAKE_QODER_ARGS_FILE="$TOP/args-slow3" QODERCLICN_BIN="$STUB" \
  "$FAKE3/scripts/agent-run" -a qoder -w "$FIXTURES" -l override-run -- "slow" \
  >"$TOP/slow3-out.json" 2>"$TOP/slow3-err.txt" &
run_pid=$!
running3=""
for i in {1..50}; do
  f=("$TOP/cfg/agent-delegate/running"/*.json(N))
  if (( ${#f} )); then running3="${f[1]}"; break; fi
  python3 -I -c 'import time; time.sleep(0.1)' 2>/dev/null
done
[[ -n "$running3" ]] && ok || bad "state override run appears in canonical running dir"
if [[ -n "$running3" ]]; then
  python3 -I - "$running3" <<'PYREC3' && ok || bad "state override record state_dir"
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["state_dir"].endswith("/state-override"), doc
PYREC3
fi
wait $run_pid
rc=$?
assert_eq "state override run rc" "$rc" 0
[[ ! -e "$TOP/state-override/running" ]] && ok || bad "state override must not create <state>/running"

finish
