#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

DSH_OK="$DATA/dsh-ok.ndjson"
WB_OK="$(fixture workbuddy-success.json)"
DOUBAO_OK="$(fixture doubao-success.json)"

# --- 50. relative TMPDIR works for adapters that cd into AD_CWD --------------
mkdir -p "$TOP/reltmp"
out="$(cd "$TOP" && TMPDIR=reltmp FAKE_DSH_NDJSON_FILE="$DSH_OK" \
  FAKE_DSH_ARGS_FILE="$TOP/args-rel-dsh" FAKE_DSH_STDIN_FILE="$TOP/stdin-rel-dsh" \
  DSH_BIN="$DSH_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-rel-dsh" \
  "$RUN" -a dsh -w "$FIXTURES" -- "relative tmp dsh")"
rc=$?
assert_eq "dsh relative TMPDIR rc" "$rc" 0
assert_eq "dsh relative TMPDIR stdin" "$(cat "$TOP/stdin-rel-dsh")" "relative tmp dsh"

out="$(cd "$TOP" && TMPDIR=reltmp FAKE_DOUBAO_JSON="$DOUBAO_OK" \
  FAKE_DOUBAO_ARGS_FILE="$TOP/args-rel-db" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-rel-db" \
  DOUBAO_BIN="$DOUBAO_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-rel-db" \
  "$RUN" -a doubao -w "$FIXTURES" -- "relative tmp doubao")"
rc=$?
assert_eq "doubao relative TMPDIR rc" "$rc" 0
assert_eq "doubao relative TMPDIR stdin" "$(cat "$TOP/stdin-rel-db")" "relative tmp doubao"

out="$(cd "$TOP" && TMPDIR=reltmp FAKE_CODEBUDDY_JSON="$WB_OK" \
  FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-rel-wb" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-rel-wb" \
  CODEBUDDY_BIN="$CODEBUDDY_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-rel-wb" \
  "$RUN" -a workbuddy -w "$FIXTURES" -- "relative tmp workbuddy")"
rc=$?
assert_eq "workbuddy relative TMPDIR rc" "$rc" 0
assert_eq "workbuddy relative TMPDIR stdin" "$(cat "$TOP/stdin-rel-wb")" "relative tmp workbuddy"

out="$(cd "$TOP" && TMPDIR=reltmp FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
  FAKE_OPENCODE_ARGS_FILE="$TOP/args-rel-oc" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-rel-oc" \
  OPENCODE_BIN="$OPENCODE_STUB" AGENT_DELEGATE_STATE_DIR="$TOP/state-rel-oc" \
  "$RUN" -a opencode -w "$FIXTURES" -- "relative tmp opencode")"
rc=$?
assert_eq "opencode relative TMPDIR rc" "$rc" 0
assert_eq "opencode relative TMPDIR stdin" "$(cat "$TOP/stdin-rel-oc")" "relative tmp opencode"

# --- 51. interrupted runs remove adapter temp files --------------------------
run_interrupted() {
  local agent=$1 iso="$TOP/tmp-$1"
  mkdir -p "$iso"
  case "$agent" in
    qoder)
      FAKE_QODER_SLEEP=3 QODERCLICN_BIN="$STUB" TMPDIR="$iso" \
        AGENT_DELEGATE_STATE_DIR="$TOP/state-term-$agent" \
        "$RUN" -a qoder -w "$FIXTURES" -- "slow" >/dev/null 2>&1 &
      ;;
    dsh)
      FAKE_DSH_SLEEP=3 DSH_BIN="$DSH_STUB" FAKE_DSH_NDJSON_FILE="$DSH_OK" \
        FAKE_DSH_ARGS_FILE="$TOP/args-term-dsh" FAKE_DSH_STDIN_FILE="$TOP/stdin-term-dsh" \
        TMPDIR="$iso" AGENT_DELEGATE_STATE_DIR="$TOP/state-term-$agent" \
        "$RUN" -a dsh -w "$FIXTURES" -- "slow" >/dev/null 2>&1 &
      ;;
    doubao)
      FAKE_DOUBAO_SLEEP=3 DOUBAO_BIN="$DOUBAO_STUB" FAKE_DOUBAO_JSON="$DOUBAO_OK" \
        FAKE_DOUBAO_ARGS_FILE="$TOP/args-term-doubao" FAKE_DOUBAO_STDIN_FILE="$TOP/stdin-term-doubao" \
        TMPDIR="$iso" AGENT_DELEGATE_STATE_DIR="$TOP/state-term-$agent" \
        "$RUN" -a doubao -w "$FIXTURES" -- "slow" >/dev/null 2>&1 &
      ;;
    workbuddy)
      FAKE_CODEBUDDY_SLEEP=3 CODEBUDDY_BIN="$CODEBUDDY_STUB" FAKE_CODEBUDDY_JSON="$WB_OK" \
        FAKE_CODEBUDDY_ARGS_FILE="$TOP/args-term-workbuddy" FAKE_CODEBUDDY_STDIN_FILE="$TOP/stdin-term-workbuddy" \
        TMPDIR="$iso" AGENT_DELEGATE_STATE_DIR="$TOP/state-term-$agent" \
        "$RUN" -a workbuddy -w "$FIXTURES" -- "slow" >/dev/null 2>&1 &
      ;;
    opencode)
      FAKE_OPENCODE_SLEEP=3 OPENCODE_BIN="$OPENCODE_STUB" FAKE_OPENCODE_NDJSON_FILE="$DATA/opencode-success.ndjson" \
        FAKE_OPENCODE_ARGS_FILE="$TOP/args-term-opencode" FAKE_OPENCODE_STDIN_FILE="$TOP/stdin-term-opencode" \
        TMPDIR="$iso" AGENT_DELEGATE_STATE_DIR="$TOP/state-term-$agent" \
        "$RUN" -a opencode -w "$FIXTURES" -- "slow" >/dev/null 2>&1 &
      ;;
  esac
  local pid=$!
  local i f
  for i in {1..100}; do
    f=("$iso"/*(N))
    (( ${#f} )) && break
    python3 -I -c 'import time; time.sleep(0.05)'
  done
  python3 -I -c 'import time; time.sleep(0.2)'
  kill -TERM "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  local rc=$?
  assert_eq "$agent interrupted rc" "$rc" 143
  f=("$iso"/*(N))
  assert_eq "$agent interrupted temp files cleaned" "${#f}" 0
}

for agent in qoder dsh doubao workbuddy opencode; do
  run_interrupted "$agent" 2>/dev/null
done

finish
