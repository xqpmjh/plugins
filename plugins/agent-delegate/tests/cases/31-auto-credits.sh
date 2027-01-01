#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

SUCCESS_JSON="$(fixture qoder-success.json)"
DOUBAO_OK="$(fixture doubao-success.json)"

# --- 40. --credits: history stats, estimate, unavailable balance -----------
STATE_CR="$TOP/state-credits"
mkdir -p "$STATE_CR"
python3 -I - "$STATE_CR/runs.jsonl" <<'PY'
import json, sys
samples = [1.0, 2.0, 0.5, 4.0, 8.0, 0.75, 2.25, 3.0, 98.3531, 1.5]
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i, cr in enumerate(samples):
        f.write(json.dumps({"ts": "2026-12-2%dT10:00:00Z" % (i % 7), "agent": "qoder",
                            "label": "r%d" % i, "ok": True, "credits_run": cr,
                            "duration_ms": 1000}) + "\n")
    f.write(json.dumps({"ts": "2026-12-26T14:02:52Z", "agent": "qoder", "label": "last",
                        "ok": True, "credits_run": 2.0, "duration_ms": 46969}) + "\n")
    f.write(json.dumps({"ts": "2026-12-25T10:00:00Z", "agent": "dsh", "label": "d1",
                        "ok": True, "credits_run": None}) + "\n")
    f.write(json.dumps({"ts": "2026-12-20T10:00:00Z", "agent": "doubao", "label": "b1",
                        "ok": True, "credits_run": None}) + "\n")
    f.write(json.dumps({"ts": "2026-12-28T10:00:00Z", "agent": "workbuddy", "label": "w1",
                        "ok": True, "credits_run": 0}) + "\n")
PY
out="$(AGENT_DELEGATE_STATE_DIR="$STATE_CR" "$RUN" -a qoder --credits --json)"
rc=$?
assert_eq "credits json rc" "$rc" 0
python3 -I - "$out" <<'PY' && ok || bad "credits qoder json fields"
import json, sys
doc = json.loads(sys.argv[1])
assert len(doc["agents"]) == 1
d = doc["agents"][0]
assert d["agent"] == "qoder"
assert d["balance"]["available"] is False
assert "no balance command" in d["balance"]["error"]
h = d["history"]
assert h["runs"] == 11 and h["with_credits"] == 11, h
assert h["median_credits_run"] == 2.0 and h["p90_credits_run"] == 8.0, h
assert h["max_credits_run"] == 98.3531 and h["last_run"]["ts"] == "2026-12-26T14:02:52Z"
e = d["estimate"]
assert e["samples"] == 11 and e["median"] == 2.0 and e["p90"] == 8.0
assert e["remaining_runs_at_p90"] is None
PY
out="$(AGENT_DELEGATE_STATE_DIR="$STATE_CR" "$RUN" -a qoder --credits)"
assert_contains "credits human agent" "$out" "agent: qoder"
assert_contains "credits human history" "$out" "11 runs, 11 with reported credits"
assert_contains "credits human balance" "$out" "balance: unavailable"

out="$(AGENT_DELEGATE_STATE_DIR="$STATE_CR" "$RUN" -a auto --credits --json)"
rc=$?
assert_eq "credits all rc" "$rc" 0
python3 -I - "$out" <<'PY' && ok || bad "credits all adapters"
import json, sys
d = json.loads(sys.argv[1])
agents = {a["agent"]: a for a in d["agents"]}
assert set(agents) == {"qoder", "dsh", "doubao", "workbuddy", "opencode"}, sorted(agents)
assert agents["qoder"]["history"]["runs"] == 11
assert agents["dsh"]["balance"]["available"] is False
assert agents["doubao"]["balance"]["available"] is False
assert agents["workbuddy"]["balance"]["available"] is False
assert "codebuddy CLI has no balance command" in agents["workbuddy"]["balance"]["error"]
assert agents["opencode"]["balance"]["available"] is False
assert "opencode CLI has no balance command" in agents["opencode"]["balance"]["error"]
PY
if command -v node >/dev/null 2>&1; then
  out="$(AGENT_DELEGATE_STATE_DIR="$STATE_CR" "$RUN" -a dsh --credits --json)"
  rc=$?
  assert_eq "credits dsh rc" "$rc" 0
  python3 -I - "$out" <<'PY' && ok || bad "credits dsh signed-out balance"
import json, sys
d = json.loads(sys.argv[1])["agents"][0]
assert d["agent"] == "dsh" and d["balance"]["available"] is False
assert "not signed in for QwenWork" in d["balance"]["error"]
PY
  out="$(node "$PLUGIN/scripts/qwenwork-balance.mjs" --site nope 2>&1)"
  rc=$?
  assert_eq "qwenwork-balance bad site rc" "$rc" 1
  assert_contains "qwenwork-balance bad site msg" "$out" "unknown site"
  printf '{not-json sentinel-cred\n' > "$TOP/cred-bad.json"
  out="$(QWENWORK_SITE=cn QWENWORK_CREDENTIAL_FILE="$TOP/cred-bad.json" \
    QWENWORK_INTL_CREDENTIAL_FILE="$TOP/cred-bad.json" \
    node "$PLUGIN/scripts/qwenwork-balance.mjs" 2>&1)"
  rc=$?
  assert_eq "qwenwork-balance invalid json rc" "$rc" 1
  assert_contains "qwenwork-balance invalid json msg" "$out" '"error":"SCHEMA_INVALID: 本机凭据文件不是合法 JSON。"'
  [[ "$out" != *sentinel-cred* ]] && ok || bad "qwenwork-balance invalid json leaked content"
fi
out="$("$RUN" -a nope --credits 2>&1)"
rc=$?
assert_eq "credits bad agent rc" "$rc" 2
assert_contains "credits bad agent msg" "$out" "unknown agent: nope"

# --- 41. -a auto: least recently used when balances are unknown -------------
STATE_AUTO="$TOP/state-auto"
mkdir -p "$STATE_AUTO"
printf '%s\n' '{"ts":"2026-12-26T10:00:00Z","agent":"qoder","ok":true}' \
  '{"ts":"2026-12-20T10:00:00Z","agent":"doubao","ok":true}' > "$STATE_AUTO/runs.jsonl"
env_auto=(DSH_BIN="$TOP/no-such-dsh" QODERCLICN_BIN="$STUB" DOUBAO_BIN="$DOUBAO_STUB" \
  CODEBUDDY_BIN="$TOP/no-such-codebuddy" OPENCODE_BIN="$TOP/no-such-opencode" \
  AGENT_DELEGATE_STATE_DIR="$STATE_AUTO")
out="$(env "${env_auto[@]}" FAKE_DOUBAO_JSON="$DOUBAO_OK" FAKE_DOUBAO_ARGS_FILE="$TOP/args-auto-db" \
  FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-auto-db" \
  "$RUN" -a auto -w "$FIXTURES" -l auto-lru-1 -- "auto task")"
rc=$?
assert_eq "auto lru first rc" "$rc" 0
assert_contains "auto lru first agent" "$out" '"agent": "doubao"'
assert_contains "auto lru first requested" "$out" '"requested_agent": "auto"'
assert_contains "auto lru first reason" "$out" 'least recently used (last run 2026-12-20T10:00:00Z)'

out="$(env "${env_auto[@]}" FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-auto-q" \
  "$RUN" -a auto -w "$FIXTURES" -l auto-lru-2 -- "auto task 2")"
rc=$?
assert_eq "auto lru second rc" "$rc" 0
assert_contains "auto lru second agent" "$out" '"agent": "qoder"'
assert_contains "auto lru second reason" "$out" 'least recently used (last run 2026-12-26T10:00:00Z)'
python3 -I - "$STATE_AUTO/runs.jsonl" <<'PY' && ok || bad "auto record fields in state log"
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
assert lines[-1]["agent"] == "qoder" and lines[-1]["requested_agent"] == "auto"
assert "least recently used" in lines[-1]["selection_reason"]
PY

out="$(env "${env_auto[@]}" "$RUN" -a auto --list-models 2>&1)"
rc=$?
assert_eq "auto list-models rc" "$rc" 2
assert_contains "auto list-models msg" "$out" "needs a specific agent"

# dsh declares adapter_auto_exclude: even when its CLI resolves it is skipped by -a auto.
out="$(env "${env_auto[@]}" DSH_BIN="$DSH_STUB" QODERCLICN_BIN="$TOP/no-such-qoder" \
  DOUBAO_BIN="$TOP/no-such-doubao" \
  "$RUN" -a auto -w "$FIXTURES" -l auto-excluded-only -- "x" 2>&1)"
rc=$?
assert_eq "auto only-excluded rc" "$rc" 2
assert_contains "auto only-excluded msg" "$out" "no auto-eligible adapters available"
assert_contains "auto only-excluded names dsh" "$out" "excluded from -a auto: dsh"

# --- 42. -a auto with known balances (temp plugin copy with fake adapters) --
FAKE_PLUGIN="$TOP/fake-plugin"
mkdir -p "$FAKE_PLUGIN/scripts/adapters"
cp "$RUN" "$PLUGIN/scripts/agent_run_helper.py" "$PLUGIN/scripts/agent-state.py" "$PLUGIN/scripts/agent_state_running.py" "$PLUGIN/scripts/agent_state_credits.py" "$FAKE_PLUGIN/scripts/"
cp "$PLUGIN/scripts/adapters/qoder.sh" "$FAKE_PLUGIN/scripts/adapters/"
write_fake_adapter() {
  local name="$1" balance="$2" result="$3"
  cat > "$FAKE_PLUGIN/scripts/adapters/${name}.sh" <<EOF
adapter_name="${name}"
adapter_default_model="${name}-model"
adapter_default_effort=""
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits)
adapter_balance() { print -r -- '${balance}'; }
adapter_run() {
  print -r -- '{"is_error":false,"result":"${result}","credits":10.0,"credits_scope":"run","usage_source":"reported"}'
}
EOF
}
write_fake_adapter rich '{"available":true,"remaining":1234.5,"total":2000,"used":765.5,"used_percentage":38.28,"source":"fake-pro","plan":"pro"}' rich-pong
write_fake_adapter poor '{"available":true,"remaining":0,"total":100,"used":100,"used_percentage":100,"source":"fake-free"}' poor-pong
write_fake_adapter blocked '{"available":true,"remaining":9999,"total":10000,"used":1,"source":"fake-blocked"}' blocked-pong
print -r -- 'adapter_auto_exclude="test exclusion"' >> "$FAKE_PLUGIN/scripts/adapters/blocked.sh"
chmod +x "$FAKE_PLUGIN/scripts/agent-run"
FAKE_STATE="$TOP/state-fake"
mkdir -p "$FAKE_STATE"
python3 -I - "$FAKE_STATE/runs.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i in range(10):
        f.write(json.dumps({"ts": "2026-12-2%dT10:00:00Z" % (i % 7), "agent": "rich",
                            "ok": True, "credits_run": float(i + 1)}) + "\n")
PY
out="$(AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" "$FAKE_PLUGIN/scripts/agent-run" -a rich --credits --json)"
rc=$?
assert_eq "credits rich rc" "$rc" 0
python3 -I - "$out" <<'PY' && ok || bad "credits rich known balance"
import json, sys
d = json.loads(sys.argv[1])["agents"][0]
b = d["balance"]
assert b["available"] is True and b["remaining"] == 1234.5 and b["source"] == "fake-pro"
h = d["history"]
assert h["with_credits"] == 10 and h["median_credits_run"] == 5.5 and h["p90_credits_run"] == 9.0
e = d["estimate"]
assert e["remaining_runs_at_p90"] == 137 and e["remaining_runs_at_median"] == 224
assert e["enough_for_p90"] is True
PY
out="$(AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" "$FAKE_PLUGIN/scripts/agent-run" -a rich --credits)"
assert_contains "credits rich human balance" "$out" "balance: 1234.5 remaining"
assert_contains "credits rich human runs" "$out" "remaining covers ~137 runs at p90"

out="$(QODERCLICN_BIN="$STUB" AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" \
  "$FAKE_PLUGIN/scripts/agent-run" -a auto -w "$FIXTURES" -l auto-known -- "x")"
rc=$?
assert_eq "auto known rc" "$rc" 0
assert_contains "auto known agent" "$out" '"agent": "rich"'
assert_contains "auto known reason" "$out" 'rich has the highest known remaining balance (1234.5 credits)'
assert_contains "auto known result" "$out" '"result": "rich-pong"'

mv "$FAKE_PLUGIN/scripts/adapters/rich.sh" "$TOP/rich.sh.off"
out="$(FAKE_QODER_JSON="$SUCCESS_JSON" FAKE_QODER_ARGS_FILE="$TOP/args-auto-unknown" QODERCLICN_BIN="$STUB" \
  AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" \
  "$FAKE_PLUGIN/scripts/agent-run" -a auto -w "$FIXTURES" -l auto-unknown -- "x")"
rc=$?
assert_eq "auto unknown-over-zero rc" "$rc" 0
assert_contains "auto unknown-over-zero agent" "$out" '"agent": "qoder"'
assert_contains "auto unknown-over-zero reason" "$out" 'no known remaining balance'
mv "$FAKE_PLUGIN/scripts/adapters/qoder.sh" "$TOP/qoder.sh.off"
out="$(AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" \
  "$FAKE_PLUGIN/scripts/agent-run" -a auto -w "$FIXTURES" -l auto-zero -- "x")"
rc=$?
assert_eq "auto exhausted rc" "$rc" 0
assert_contains "auto exhausted agent" "$out" '"agent": "poor"'
assert_contains "auto exhausted reason" "$out" 'all known balances are exhausted'

# The excluded adapter is skipped even when it has the highest balance, but -a <name> still runs it.
out="$(AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" \
  "$FAKE_PLUGIN/scripts/agent-run" -a blocked -w "$FIXTURES" -l blocked-explicit -- "x")"
rc=$?
assert_eq "excluded adapter explicit rc" "$rc" 0
assert_contains "excluded adapter explicit result" "$out" '"result": "blocked-pong"'
mv "$FAKE_PLUGIN/scripts/adapters/poor.sh" "$TOP/poor.sh.off"
out="$(AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" \
  "$FAKE_PLUGIN/scripts/agent-run" -a auto -w "$FIXTURES" -l auto-only-blocked -- "x" 2>&1)"
rc=$?
assert_eq "auto only-excluded fake rc" "$rc" 2
assert_contains "auto only-excluded fake msg" "$out" "no auto-eligible adapters available"
assert_contains "auto only-excluded fake names" "$out" "excluded from -a auto: blocked"

# A 4-model fallback chain stops after three consecutive rate-limit failures and waits with a non-zero base.
cat > "$FAKE_PLUGIN/scripts/adapters/chain.sh" <<'EOF'
adapter_name="chain"
adapter_default_model="chain-m1"
adapter_default_effort=""
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits)
adapter_fallback_models=(chain-m2 chain-m3 chain-m4)
adapter_run() {
  print -r -- "${AD_MODEL}" >> "$CHAIN_LOG"
  print -r -- '{"is_error":true,"error":"429 Too Many Requests","usage_source":"unknown"}'
  return 1
}
EOF
out="$(CHAIN_LOG="$TOP/chain-models.log" AGENT_DELEGATE_BACKOFF_BASE=0.01 \
  AGENT_DELEGATE_STATE_DIR="$FAKE_STATE" \
  "$FAKE_PLUGIN/scripts/agent-run" -a chain -w "$FIXTURES" -l chain-rl -- "x" 2>"$TOP/err-chain-rl")"
rc=$?
assert_eq "chain rl rc" "$rc" 1
assert_eq "chain rl three calls" "$(wc -l < "$TOP/chain-models.log" | tr -d ' ')" 3
assert_eq "chain rl models" "$(tr '\n' ' ' < "$TOP/chain-models.log")" "chain-m1 chain-m2 chain-m3 "
assert_contains "chain rl first wait" "$(cat "$TOP/err-chain-rl")" "waiting 0.01s before retrying with chain-m2"
assert_contains "chain rl second switch" "$(cat "$TOP/err-chain-rl")" "before retrying with chain-m3"
assert_contains "chain rl stop msg" "$(cat "$TOP/err-chain-rl")" "rate-limited 3 times in a row"
assert_contains "chain rl stop chain" "$(cat "$TOP/err-chain-rl")" "stopping the fallback chain"

# Zero-cost history with a known balance reports unlimited coverage.
cat > "$FAKE_PLUGIN/scripts/adapters/free.sh" <<'EOF'
adapter_name="free"
adapter_default_model="free-model"
adapter_default_effort=""
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits)
adapter_balance() { print -r -- '{"available":true,"remaining":100,"source":"fake-free"}'; }
adapter_run() { print -r -- '{"is_error":false,"result":"free-pong","credits":0,"credits_scope":"run","usage_source":"reported"}'; }
EOF
FREE_STATE="$TOP/state-free"
mkdir -p "$FREE_STATE"
python3 -I - "$FREE_STATE/runs.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i in range(2):
        f.write(json.dumps({"ts": "2026-12-2%dT10:00:00Z" % (i % 7), "agent": "free",
                            "ok": True, "credits_run": 0}) + "\n")
PY
out="$(AGENT_DELEGATE_STATE_DIR="$FREE_STATE" "$FAKE_PLUGIN/scripts/agent-run" -a free --credits --json)"
rc=$?
assert_eq "credits free rc" "$rc" 0
python3 -I - "$out" <<'PY' && ok || bad "credits free unlimited zero-cost estimate"
import json, sys
d = json.loads(sys.argv[1])["agents"][0]
e = d["estimate"]
assert e["samples"] == 2 and e["median"] == 0 and e["p90"] == 0, e
assert e["remaining_runs_at_p90"] == "unlimited" and e["remaining_runs_at_median"] == "unlimited", e
assert e["enough_for_p90"] is True, e
PY
out="$(AGENT_DELEGATE_STATE_DIR="$FREE_STATE" "$FAKE_PLUGIN/scripts/agent-run" -a free --credits)"
assert_contains "credits free human unlimited" "$out" "remaining covers unlimited runs at p90"

STATE_ZERO="$TOP/state-zero-sample"
mkdir -p "$STATE_ZERO"
printf '%s\n' '{"ts":"2026-12-28T10:00:00Z","agent":"workbuddy","ok":false,"credits_run":null}' > "$STATE_ZERO/runs.jsonl"
out="$(AGENT_DELEGATE_STATE_DIR="$STATE_ZERO" "$RUN" -a workbuddy --credits)"
assert_contains "zero-sample workbuddy history" "$out" "history: 1 runs, 0 with reported credits"
[[ "$out" != *"does not report per-run credits"* ]] && ok || bad "zero-sample workbuddy wrongly says CLI does not report"
out="$(AGENT_DELEGATE_STATE_DIR="$STATE_CR" "$RUN" -a doubao --credits)"
assert_contains "zero-sample doubao history" "$out" "does not report per-run credits"

finish
