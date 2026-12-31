# opencode adapter for scripts/agent-run (sourced, not executed directly).
# Drives OpenCode CLI (`opencode`) in headless `run --format json` mode.
adapter_name="opencode"
adapter_default_model="opencode/deepseek-v4.1-flash-free"
adapter_default_effort=""
adapter_default_permission="plan"
adapter_allowed_permissions=(plan build auto)
# Tried in order when the default model fails (only when -m is omitted).
adapter_fallback_models=("opencode/mimo-v2.6-flash-free" "openrouter/z-ai/glm-5.3:free")

adapter_bin() {
  local b="${OPENCODE_BIN:-}"
  if [[ -n "$b" ]]; then
    [[ -x "$b" ]] || return 1
    print -r -- "$b"
    return 0
  fi
  local c
  for c in "$HOME/.opencode/bin/opencode" \
           "${XDG_BIN_HOME:-$HOME/.local/bin}/opencode"; do
    if [[ -x "$c" ]]; then
      print -r -- "$c"
      return 0
    fi
  done
  if command -v -- opencode >/dev/null 2>&1; then
    command -v -- opencode
    return 0
  fi
  return 1
}

adapter_list_models() {
  local bin
  bin="$(adapter_bin)" || {
    print -u2 -- "opencode: opencode CLI not found; install opencode or set OPENCODE_BIN"
    return 127
  }
  bin="${bin:A}"
  "$bin" models 2>/dev/null
}

adapter_run() {
  local bin
  if ! bin="$(adapter_bin)"; then
    print -r -- '{"is_error":true,"error":"opencode CLI not found; install opencode or set OPENCODE_BIN","usage_source":"unknown"}'
    return 127
  fi
  bin="${bin:A}"

  if [[ -n "$AD_MAX_TURNS" ]]; then
    print -r -- '{"is_error":true,"error":"opencode adapter does not support -t; opencode runs a task to completion","usage_source":"unknown"}'
    return 2
  fi
  if [[ -n "$AD_EFFORT" ]]; then
    print -r -- '{"is_error":true,"error":"opencode adapter does not support -r; pass a model variant via -m provider/model#variant","usage_source":"unknown"}'
    return 2
  fi

  local -a perm_args
  case "$AD_PERM" in
    plan) perm_args=(--agent plan) ;;
    build) perm_args=(--agent build) ;;
    auto) perm_args=(--agent build --auto) ;;
    *)
      print -r -- '{"is_error":true,"error":"opencode adapter does not support this permission mode","usage_source":"unknown"}'
      return 2
      ;;
  esac

  local -a args
  args=(run --format json "${perm_args[@]}")
  [[ -n "${AD_RESUME_SESSION:-}" ]] && args+=(--session "$AD_RESUME_SESSION")
  [[ -n "$AD_MODEL" ]] && args+=(--model "$AD_MODEL")

  if (( ${AD_DRY_RUN:-0} )); then
    OPENCODE_DRY_PROMPT="$AD_PROMPT" OPENCODE_DRY_MODEL="$AD_MODEL" \
    OPENCODE_DRY_PERM="$AD_PERM" OPENCODE_DRY_RESUME="${AD_RESUME_SESSION:-}" \
    OPENCODE_DRY_CWD="$AD_CWD" \
    python3 -I - "$bin" "${args[@]}" <<'PY'
import json, os, sys
e = os.environ
cmd = sys.argv[1:]
print(json.dumps({"dry_run": True, "agent": "opencode", "command": cmd,
                  "stdin": e.get("OPENCODE_DRY_PROMPT", ""),
                  "model": e.get("OPENCODE_DRY_MODEL") or None,
                  "reasoning_effort": None,
                  "resume_session": e.get("OPENCODE_DRY_RESUME") or None,
                  "cwd": e.get("OPENCODE_DRY_CWD"),
                  "permission_mode": e.get("OPENCODE_DRY_PERM")},
                 ensure_ascii=False))
PY
    return $?
  fi

  local prompt_file tmp err rc start_ms end_ms norm_rc
  prompt_file="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-opencode.prompt.XXXXXX")" || {
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  tmp="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-opencode.out.XXXXXX")" || {
    rm -f "$prompt_file"
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  err="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-opencode.err.XXXXXX")" || {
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
  ( cd "$AD_CWD" && "$bin" "${args[@]}" < "$prompt_file" ) >"$tmp" 2>"$err"
  rc=$?
  end_ms="$(python3 -I -c 'import time; print(int(time.time() * 1000))')"

  OPENCODE_RC="$rc" OPENCODE_START_MS="$start_ms" OPENCODE_END_MS="$end_ms" \
  OPENCODE_RESUME="${AD_RESUME_SESSION:-}" \
  python3 -I - "$tmp" "$err" <<'PY'
import json, math, os, sys

out_path, err_path = sys.argv[1], sys.argv[2]
rc = int(os.environ.get("OPENCODE_RC", "0") or 0)
text = open(out_path, encoding="utf-8", errors="replace").read()
err_text = open(err_path, encoding="utf-8", errors="replace").read()

events = []
malformed = 0
for line in text.splitlines():
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        ev = json.loads(line)
    except Exception:
        malformed += 1
        continue
    if isinstance(ev, dict):
        events.append(ev)

def event_error(ev):
    err_obj = ev.get("error") if isinstance(ev.get("error"), dict) else {}
    t = err_obj.get("type") if isinstance(err_obj.get("type"), str) and err_obj.get("type") else None
    m = err_obj.get("message") if isinstance(err_obj.get("message"), str) and err_obj.get("message") else None
    return t, m

error_events = [ev for ev in events if ev.get("type") == "error"]
retry_events = [ev for ev in events if ev.get("type") == "retry"]
err_type = None
retry_type = None
retry_msg = None
messages = []
for ev in error_events:
    t, m = event_error(ev)
    if t and err_type is None:
        err_type = t
    if m and m not in messages:
        messages.append(m)
for ev in retry_events:
    t, m = event_error(ev)
    if t:
        retry_type = t
    if m:
        retry_msg = m
err_msg = "; ".join(messages)[:1000] if messages else None

texts = []
session_id = None
stop_reasons = []
total_cost = None
step_count = 0
models = set()
current_mid = None
for ev in events:
    sid = ev.get("sessionID")
    if session_id is None and isinstance(sid, str) and sid:
        session_id = sid
    part = ev.get("part") if isinstance(ev.get("part"), dict) else {}
    psid = part.get("sessionID")
    if session_id is None and isinstance(psid, str) and psid:
        session_id = psid
    etype = ev.get("type")
    mid = part.get("messageID") if isinstance(part.get("messageID"), str) and part.get("messageID") else None
    if mid is None:
        top_mid = ev.get("messageID")
        mid = top_mid if isinstance(top_mid, str) and top_mid else None
    if etype == "step_start" and mid:
        current_mid = mid
    if etype == "text":
        t = part.get("text")
        if isinstance(t, str) and t:
            texts.append((mid or current_mid, t))
    elif etype == "step_finish":
        step_count += 1
        r = part.get("reason")
        if isinstance(r, str) and r:
            stop_reasons.append(r)
        c = part.get("cost")
        if isinstance(c, (int, float)) and not isinstance(c, bool) and math.isfinite(c):
            total_cost = (total_cost or 0) + c
    for candidate in (ev.get("modelID"), part.get("modelID"), part.get("model")):
        if isinstance(candidate, str) and candidate:
            models.add(candidate)
if session_id is None:
    resume = os.environ.get("OPENCODE_RESUME")
    if isinstance(resume, str) and resume:
        session_id = resume

result = None
if texts:
    last_mid, last_text = texts[-1]
    parts = [t for mid, t in texts if mid == last_mid] if last_mid is not None else [last_text]
    result = "\n".join(parts)

stop_reason = stop_reasons[-1] if stop_reasons else None
incomplete_reason = None
if rc == 0 and not error_events and events:
    if stop_reason is None:
        incomplete_reason = "opencode ended without a final step_finish"
    elif stop_reason == "tool-calls":
        incomplete_reason = "opencode ended after tool calls without a final response"
    elif stop_reason != "stop":
        incomplete_reason = "opencode ended with stop reason '%s'" % stop_reason
    elif not result:
        incomplete_reason = "opencode completed without a text response"
is_error = bool(error_events) or rc != 0 or incomplete_reason is not None
if not events and not is_error:
    is_error = True
if is_error and err_msg is None and retry_msg and rc != 0 and not stop_reasons:
    err_msg = retry_msg[:1000]
    if err_type is None:
        err_type = retry_type
if is_error:
    if err_msg is None:
        tail = (err_text.strip().splitlines() or [""])[-1][:300]
        if rc != 0:
            if events:
                err_msg = "opencode exited %d" % rc
            else:
                err_msg = "opencode produced no JSON events (exit %d)" % rc + ((" (%d malformed JSON line(s))" % malformed) if malformed else "")
            if tail:
                err_msg = "%s: %s" % (err_msg, tail)
        elif error_events:
            err_msg = err_type or "opencode reported error"
        elif incomplete_reason:
            err_msg = incomplete_reason
        else:
            tail = (err_text.strip().splitlines() or [""])[-1][:300]
            err_msg = "opencode produced no JSON events (exit 0)" + ((" (%d malformed JSON line(s))" % malformed) if malformed else "") + ((": " + tail) if tail else "")
    if err_msg and err_type and err_type not in err_msg:
        err_msg = "%s (%s)" % (err_msg, err_type)

start_ms = int(os.environ.get("OPENCODE_START_MS", "0") or 0)
end_ms = int(os.environ.get("OPENCODE_END_MS", "0") or 0)
wall_ms = end_ms - start_ms if start_ms and end_ms >= start_ms else None

out = {
    "is_error": bool(is_error),
    "result": result,
    "error": err_msg,
    "error_code": err_type,
    "subtype": None,
    "stop_reason": stop_reason,
    "num_turns": step_count if step_count else None,
    "duration_ms": wall_ms,
    "duration_api_ms": None,
    "credits": None,
    "credits_scope": "run",
    "cost_usd": total_cost,
    "usage_source": "unknown",
    "models": sorted(models),
    "session_id": session_id,
}
print(json.dumps(out, ensure_ascii=False))
PY
  norm_rc=$?
  if (( norm_rc != 0 )); then
    cat "$err" >&2
    rm -f "$prompt_file" "$tmp" "$err"
    print -r -- '{"is_error":true,"error":"opencode output normalization failed","usage_source":"unknown"}'
    return 1
  fi
  rm -f "$prompt_file" "$tmp" "$err"
  return $rc
}
