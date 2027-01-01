#!/bin/zsh
# Shared harness for tests/cases/*.sh: paths, assertions, temp dir and CLI stubs (qoderclicn, dsh, doubao, codebuddy, opencode).
set -u

HERE="${${(%):-%x}:A:h}"
PLUGIN="${HERE:h}"
RUN="${PLUGIN}/scripts/agent-run"
FIXTURES="${HERE}/fixtures"
DATA="${HERE}/data"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); print -u2 -- "FAIL: $*"; }
assert_eq() { [[ "$2" == "$3" ]] && ok || bad "$1: expected [$3], got [$2]"; }
assert_contains() { [[ "$2" == *"$3"* ]] && ok || bad "$1: missing [$3] in [$2]"; }
has_line() { print -r -- "$args" | grep -Fxq -- "$2" && ok || bad "$1: missing arg line [$2]"; }
fixture() { cat "$DATA/$1"; }

TOP="$(mktemp -d "${TMPDIR:-/tmp}/agent-delegate-test.XXXXXX")" || exit 1
trap 'rm -rf "$TOP"' EXIT
# Keep default state writes inside the temp dir; cases that test explicit state dirs override it.
export AGENT_DELEGATE_STATE_DIR="$TOP/state-default"
# Most cases skip heartbeat/status progress; the runner-actions case opts back in with =1.
export AGENT_DELEGATE_HEARTBEAT_SEC=0
# Keep rate-limit backoff instant in tests; backoff cases set their own value.
export AGENT_DELEGATE_BACKOFF_BASE=0
# Keep tests off the real QwenWork credential file (and its gateway).
export QWENWORK_CREDENTIAL_FILE="$TOP/no-qwenwork-cred.json"
export QWENWORK_INTL_CREDENTIAL_FILE="$TOP/no-qwenwork-cred-intl.json"
# Do not inherit the host's Claude sandbox temp dir into prompt-file root checks.
unset CLAUDE_CODE_TMPDIR CLAUDE_TMPDIR

# Fake qoderclicn: records argv, prints warning on stderr + canned stdout.
STUB="${TOP}/fake-qoderclicn"
cat >"$STUB" <<'STUB_EOF'
#!/bin/zsh
printf '%s\n' "$@" > "$FAKE_QODER_ARGS_FILE"
if [[ "${1:-}" == "--list-models" ]]; then
  printf 'MODEL\nDeepSeek-Flash\nAuto\n'
  exit 0
fi
[[ -n "${FAKE_QODER_SLEEP:-}" ]] && python3 -I -c 'import sys, time; time.sleep(float(sys.argv[1]))' "$FAKE_QODER_SLEEP"
[[ "${FAKE_QODER_STDOUT_WARN:-0}" == 1 ]] && print -r -- "1 warning loading skill configs. Use /skills to see details."
[[ -n "${FAKE_QODER_JSON:-}" ]] && print -r -- "$FAKE_QODER_JSON"
exit "${FAKE_QODER_EXIT:-0}"
STUB_EOF
chmod +x "$STUB"

# Fake dsh: records argv and stdin, replays an NDJSON event file.
DSH_STUB="${TOP}/fake-dsh"
cat >"$DSH_STUB" <<'STUB_EOF'
#!/bin/zsh
printf '%s\n' "$@" > "$FAKE_DSH_ARGS_FILE"
[[ -n "${FAKE_DSH_SLEEP:-}" ]] && python3 -I -c 'import sys, time; time.sleep(float(sys.argv[1]))' "$FAKE_DSH_SLEEP"
cat > "$FAKE_DSH_STDIN_FILE"
[[ -n "${FAKE_DSH_NDJSON_FILE:-}" ]] && cat "$FAKE_DSH_NDJSON_FILE"
exit "${FAKE_DSH_EXIT:-0}"
STUB_EOF
chmod +x "$DSH_STUB"

# Fake doubao: records argv and stdin, replays a JSON result or model list.
DOUBAO_STUB="${TOP}/fake-doubao"
cat >"$DOUBAO_STUB" <<'STUB_EOF'
#!/bin/zsh
printf '%s\n' "$@" > "$FAKE_DOUBAO_ARGS_FILE"
if [[ "${1:-}" == "model" && "${2:-}" == "list" ]]; then
  [[ -n "${FAKE_DOUBAO_MODELS:-}" ]] && print -r -- "$FAKE_DOUBAO_MODELS"
  exit "${FAKE_DOUBAO_EXIT:-0}"
fi
[[ -n "${FAKE_DOUBAO_SLEEP:-}" ]] && python3 -I -c 'import sys, time; time.sleep(float(sys.argv[1]))' "$FAKE_DOUBAO_SLEEP"
cat > "$FAKE_DOUBAO_STDIN_FILE"
[[ -n "${FAKE_DOUBAO_STDERR:-}" ]] && print -u2 -r -- "$FAKE_DOUBAO_STDERR"
[[ -n "${FAKE_DOUBAO_JSON:-}" ]] && print -r -- "$FAKE_DOUBAO_JSON"
exit "${FAKE_DOUBAO_EXIT:-0}"
STUB_EOF
chmod +x "$DOUBAO_STUB"

# Fake codebuddy: records argv, CODEBUDDY_BASE_URL and stdin, replays help or JSON.
CODEBUDDY_STUB="${TOP}/fake-codebuddy"
cat >"$CODEBUDDY_STUB" <<'STUB_EOF'
#!/bin/zsh
printf '%s\n' "$@" > "$FAKE_CODEBUDDY_ARGS_FILE"
[[ -n "${FAKE_CODEBUDDY_BASE_URL_FILE:-}" ]] && print -r -- "${CODEBUDDY_BASE_URL:-}" > "$FAKE_CODEBUDDY_BASE_URL_FILE"
if [[ "${1:-}" == "--help" ]]; then
  if [[ -n "${FAKE_CODEBUDDY_HELP:-}" ]]; then
    print -r -- "$FAKE_CODEBUDDY_HELP"
  else
    print -r -- "  --model <model>  Model for the current session. Please provide the model ID. Currently supported: (hy4.1-flash, deepseek-v4.1-flash, hy4.1-flash-paid, deepseek-v4-pro)"
  fi
  exit "${FAKE_CODEBUDDY_EXIT:-0}"
fi
[[ -n "${FAKE_CODEBUDDY_SLEEP:-}" ]] && python3 -I -c 'import sys, time; time.sleep(float(sys.argv[1]))' "$FAKE_CODEBUDDY_SLEEP"
cat > "$FAKE_CODEBUDDY_STDIN_FILE"
[[ -n "${FAKE_CODEBUDDY_STDERR:-}" ]] && print -u2 -r -- "$FAKE_CODEBUDDY_STDERR"
[[ -n "${FAKE_CODEBUDDY_JSON:-}" ]] && print -r -- "$FAKE_CODEBUDDY_JSON"
exit "${FAKE_CODEBUDDY_EXIT:-0}"
STUB_EOF
chmod +x "$CODEBUDDY_STUB"

# Fake opencode: records argv and stdin, replays a model list or NDJSON events.
OPENCODE_STUB="${TOP}/fake-opencode"
cat >"$OPENCODE_STUB" <<'STUB_EOF'
#!/bin/zsh
printf '%s\n' "$@" > "$FAKE_OPENCODE_ARGS_FILE"
[[ -n "${FAKE_OPENCODE_ARGS_LOG:-}" ]] && print -r -- "ARGS $*" >> "$FAKE_OPENCODE_ARGS_LOG"
if [[ "${1:-}" == "models" ]]; then
  [[ -n "${FAKE_OPENCODE_MODELS:-}" ]] && print -r -- "$FAKE_OPENCODE_MODELS"
  exit "${FAKE_OPENCODE_MODELS_EXIT:-0}"
fi
model=""
prev=""
for arg in "$@"; do
  [[ "$prev" == "--model" ]] && model="$arg"
  prev="$arg"
done
if [[ -n "${FAKE_OPENCODE_FAIL_MODEL:-}" ]]; then
  case ",${FAKE_OPENCODE_FAIL_MODEL}," in
    *",${model},"*)
      [[ -n "${FAKE_OPENCODE_FAIL_STDERR:-}" ]] && print -u2 -r -- "$FAKE_OPENCODE_FAIL_STDERR"
      if [[ -n "${FAKE_OPENCODE_FAIL_NDJSON_FILE:-}" ]]; then
        cat "$FAKE_OPENCODE_FAIL_NDJSON_FILE"
      elif [[ -n "${FAKE_OPENCODE_FAIL_JSON:-}" ]]; then
        print -r -- "$FAKE_OPENCODE_FAIL_JSON"
      fi
      exit "${FAKE_OPENCODE_FAIL_EXIT:-1}"
      ;;
  esac
fi
[[ -n "${FAKE_OPENCODE_SLEEP:-}" ]] && python3 -I -c 'import sys, time; time.sleep(float(sys.argv[1]))' "$FAKE_OPENCODE_SLEEP"
cat > "$FAKE_OPENCODE_STDIN_FILE"
[[ -n "${FAKE_OPENCODE_STDERR:-}" ]] && print -u2 -r -- "$FAKE_OPENCODE_STDERR"
if [[ -n "${FAKE_OPENCODE_NDJSON_FILE:-}" ]]; then
  cat "$FAKE_OPENCODE_NDJSON_FILE"
elif [[ -n "${FAKE_OPENCODE_JSON:-}" ]]; then
  print -r -- "$FAKE_OPENCODE_JSON"
fi
exit "${FAKE_OPENCODE_EXIT:-0}"
STUB_EOF
chmod +x "$OPENCODE_STUB"

# Print counts (or append them for tests/run.sh) and exit nonzero on failure.
finish() {
  if [[ -n "${AGENT_DELEGATE_TEST_COUNTS:-}" ]]; then
    print -r -- "$PASS $FAIL" >> "$AGENT_DELEGATE_TEST_COUNTS"
  else
    print -- "$PASS passed, $FAIL failed"
  fi
  (( FAIL == 0 ))
}
