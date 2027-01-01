# dsh adapter for scripts/agent-run (sourced, not executed directly).
# Drives DeepSeek Harness headless mode (`dsh --profile headless`); the profile selects the model/provider.
adapter_name="dsh"
adapter_default_model=""
adapter_default_effort=""
adapter_default_permission="workspace-write"
adapter_allowed_permissions=(read-only workspace-write)
# `-a auto` skips this adapter: the connector is third-party (see README "QwenWork via DSH").
adapter_auto_exclude="third-party QwenWork connector (QwenWork legal notice prohibits third-party automated access)"

adapter_bin() {
  local b="${DSH_BIN:-}"
  if [[ -n "$b" ]]; then
    [[ -x "$b" ]] || return 1
    print -r -- "$b"
    return 0
  fi
  if command -v -- dsh >/dev/null 2>&1; then
    command -v -- dsh
    return 0
  fi
  return 1
}

dsh_has_node() { command -v -- node >/dev/null 2>&1 }

# Optional: prints one JSON balance object for `agent-run --credits` / `-a auto`.
adapter_balance() {
  if ! dsh_has_node; then
    print -r -- '{"available":false,"error":"node not found; cannot query QwenWork balance"}'
    return 127
  fi
  node "$SCRIPT_DIR/qwenwork-balance.mjs"
}

adapter_list_models() {
  if ! dsh_has_node; then
    print -u2 -- "dsh: node not found; install Node.js >= 24.22.3 for the vendored QwenWork Connect helper"
    return 127
  fi
  node "$SCRIPT_DIR/qwenwork-models.mjs"
}

dsh_unsupported_option() {
  [[ -n "$AD_MODEL" ]] && { print -r -- '{"is_error":true,"error":"dsh adapter does not support -m; select the model in the DSH headless profile","usage_source":"unknown"}'; return 0; }
  [[ -n "$AD_EFFORT" ]] && { print -r -- '{"is_error":true,"error":"dsh adapter does not support -r; select reasoning effort in the DSH headless profile","usage_source":"unknown"}'; return 0; }
  [[ -n "$AD_MAX_TURNS" ]] && { print -r -- '{"is_error":true,"error":"dsh adapter does not support -t; DSH headless runs a task to completion","usage_source":"unknown"}'; return 0; }
  return 1
}

adapter_run() {
  local bin
  if ! bin="$(adapter_bin)"; then
    print -r -- '{"is_error":true,"error":"dsh not found; install DeepSeek Harness or set DSH_BIN","usage_source":"unknown"}'
    return 127
  fi
  bin="${bin:A}"
  if dsh_unsupported_option; then
    return 2
  fi

  # Headless has no approval channel; refuse actions that would need one.
  local -a base_args
  base_args=(--profile headless --json --permission-mode "$AD_PERM" --approval-policy never)
  [[ -n "${AD_RESUME_SESSION:-}" ]] && base_args+=(--session-id "$AD_RESUME_SESSION")

  if (( ${AD_DRY_RUN:-0} )); then
    DSH_DRY_BIN="$bin" DSH_DRY_PERM="$AD_PERM" DSH_DRY_CWD="$AD_CWD" \
    DSH_DRY_RESUME="${AD_RESUME_SESSION:-}" DSH_DRY_PROMPT="$AD_PROMPT" \
    python3 -I -c '
import json, os
e = os.environ
cmd = [e["DSH_DRY_BIN"], "--profile", "headless", "--json",
       "--permission-mode", e["DSH_DRY_PERM"], "--approval-policy", "never"]
if e.get("DSH_DRY_RESUME"):
    cmd += ["--session-id", e["DSH_DRY_RESUME"]]
cmd += ["-"]
print(json.dumps({"dry_run": True, "agent": "dsh", "command": cmd,
                  "stdin": e.get("DSH_DRY_PROMPT", ""),
                  "model": None, "reasoning_effort": None,
                  "resume_session": e.get("DSH_DRY_RESUME") or None,
                  "cwd": e.get("DSH_DRY_CWD"), "permission_mode": e.get("DSH_DRY_PERM")},
                 ensure_ascii=False))
'
    return $?
  fi

  local prompt_file tmp err rc start_ms end_ms norm_rc
  prompt_file="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-dsh.prompt.XXXXXX")" || {
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  tmp="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-dsh.out.XXXXXX")" || {
    rm -f "$prompt_file"
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  err="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-dsh.err.XXXXXX")" || {
    rm -f "$prompt_file" "$tmp"
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  prompt_file="${prompt_file:A}"
  tmp="${tmp:A}"
  err="${err:A}"
  local _f tmp_args=""
  for _f in "$prompt_file" "$tmp" "$err"; do tmp_args+=" ${(q)_f}"; done
  trap "rm -f --${tmp_args}" EXIT
  trap "rm -f --${tmp_args}; exit 130" INT
  trap "rm -f --${tmp_args}; exit 143" TERM
  trap "rm -f --${tmp_args}; exit 129" HUP

  print -rn -- "$AD_PROMPT" > "$prompt_file"
  start_ms="$(python3 -I -c 'import time; print(int(time.time() * 1000))')"
  ( cd "$AD_CWD" && "$bin" "${base_args[@]}" - < "$prompt_file" ) >"$tmp" 2>"$err"
  rc=$?
  end_ms="$(python3 -I -c 'import time; print(int(time.time() * 1000))')"

  DSH_RC="$rc" DSH_START_MS="$start_ms" DSH_END_MS="$end_ms" \
  DSH_CWD="$AD_CWD" DSH_PERM="$AD_PERM" DSH_RESUME="${AD_RESUME_SESSION:-}" \
  python3 -I - "$tmp" "$err" <<'PY'
import json, os, sys

out_path, err_path = sys.argv[1], sys.argv[2]
rc = int(os.environ.get("DSH_RC", "0") or 0)
text = open(out_path, encoding="utf-8", errors="replace").read()
err_text = open(err_path, encoding="utf-8", errors="replace").read()

events = []
for line in text.splitlines():
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        obj = json.loads(line)
    except Exception:
        continue
    if isinstance(obj, dict):
        events.append(obj)

final = None
error_event = None
session_event = None
turn_starts = 0
for ev in events:
    t = ev.get("type")
    if t == "final":
        final = ev
    elif t == "error":
        error_event = ev
    elif t == "session" and session_event is None:
        session_event = ev
    elif t == "status" and ev.get("phase") == "turn_start":
        turn_starts += 1

reason = final.get("reason") if isinstance(final, dict) else None
reason_kind = reason.get("kind") if isinstance(reason, dict) and isinstance(reason.get("kind"), str) else None
reason_error = reason.get("error") if isinstance(reason, dict) and isinstance(reason.get("error"), dict) else None

is_error = rc != 0 or error_event is not None or final is None or reason_kind != "completed"
err_msg = None
error_code = None
if isinstance(error_event, dict) and isinstance(error_event.get("message"), str):
    err_msg = error_event["message"][:1000]
if isinstance(reason_error, dict):
    code = reason_error.get("code")
    if isinstance(code, (str, int)) and not isinstance(code, bool):
        error_code = code
    msg = reason_error.get("message")
    if err_msg is None and isinstance(msg, str) and msg:
        err_msg = msg[:1000]
    if err_msg and error_code is not None and str(error_code) not in err_msg:
        err_msg = "%s (code %s)" % (err_msg, error_code)
if is_error and err_msg is None:
    if error_event is not None:
        err_msg = "dsh emitted an error event"
    elif final is None:
        tail = (err_text.strip().splitlines() or [""])[-1][:300]
        err_msg = "dsh produced no final event (exit %d)%s" % (rc, (": " + tail) if tail else "")
    elif reason_kind and reason_kind != "completed":
        err_msg = "dsh turn ended with %s" % reason_kind
    elif reason_kind is None:
        err_msg = "dsh final event has no terminal reason"
    elif rc != 0:
        err_msg = "dsh exited %d" % rc

sid = None
if isinstance(final, dict) and isinstance(final.get("sessionId"), str):
    sid = final["sessionId"]
elif isinstance(session_event, dict) and isinstance(session_event.get("sessionId"), str):
    sid = session_event["sessionId"]
result = final.get("text") if isinstance(final, dict) and isinstance(final.get("text"), str) else None
start_ms = int(os.environ.get("DSH_START_MS", "0") or 0)
end_ms = int(os.environ.get("DSH_END_MS", "0") or 0)
duration_ms = end_ms - start_ms if start_ms and end_ms >= start_ms else None

out = {
    "is_error": bool(is_error),
    "result": result,
    "error": err_msg,
    "error_code": error_code,
    "subtype": reason_kind,
    "stop_reason": reason_kind,
    "num_turns": turn_starts or None,
    "duration_ms": duration_ms,
    "duration_api_ms": None,
    "credits": None,
    "credits_scope": "run",
    "cost_usd": None,
    "usage_source": "unknown",
    "models": [],
    "session_id": sid,
}
print(json.dumps(out, ensure_ascii=False))
PY
  norm_rc=$?
  cat "$err" >&2
  rm -f "$prompt_file" "$tmp" "$err"
  if (( norm_rc != 0 )); then
    print -r -- '{"is_error":true,"error":"dsh output normalization failed","usage_source":"unknown"}'
    return 1
  fi
  return $rc
}
