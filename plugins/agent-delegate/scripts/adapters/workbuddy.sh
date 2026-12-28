# workbuddy adapter for scripts/agent-run (sourced, not executed directly).
# Drives CodeBuddy Code CLI (`codebuddy`/`cbc`, the CLI behind WorkBuddy) in headless -p mode.
# Pins CODEBUDDY_BASE_URL to the CN login domain by default; override with CODEBUDDY_BASE_URL.
adapter_name="workbuddy"
adapter_default_model="hy4.1-flash"
adapter_default_effort="high"
adapter_default_permission="dont_ask"
adapter_allowed_permissions=(dont_ask accept_edits always_allow)

adapter_bin() {
  local b="${CODEBUDDY_BIN:-}"
  if [[ -n "$b" ]]; then
    [[ -x "$b" ]] || return 1
    print -r -- "$b"
    return 0
  fi
  local c
  for c in codebuddy cbc; do
    if command -v -- "$c" >/dev/null 2>&1; then
      command -v -- "$c"
      return 0
    fi
  done
  return 1
}

adapter_list_models() {
  local bin help rc
  bin="$(adapter_bin)" || {
    print -u2 -- "workbuddy: codebuddy CLI not found; install @tencent-ai/codebuddy-code or set CODEBUDDY_BIN"
    return 127
  }
  help="$("${bin:A}" --help 2>/dev/null)"
  rc=$?
  if (( rc != 0 )); then
    print -u2 -- "workbuddy: codebuddy --help exited $rc"
    return 1
  fi
  print -r -- "$help" | python3 -I -c 'import re, sys
text = re.sub(r"\s+", " ", sys.stdin.read())
m = re.search(r"Currently supported[^:]*:\s*\(([^)]*)\)", text)
if not m:
    m = re.search(r"Currently supported[^:]*:\s*([A-Za-z0-9._-]+(?:\s*,\s*[A-Za-z0-9._-]+)+)", text)
if not m:
    print("workbuddy: could not read the model list from codebuddy --help", file=sys.stderr)
    sys.exit(1)
for item in m.group(1).split(","):
    name = item.strip()
    if name:
        print(name)'
}

adapter_run() {
  local bin
  if ! bin="$(adapter_bin)"; then
    print -r -- '{"is_error":true,"error":"codebuddy CLI not found; install @tencent-ai/codebuddy-code or set CODEBUDDY_BIN","usage_source":"unknown"}'
    return 127
  fi
  bin="${bin:A}"

  local -a perm_args
  case "$AD_PERM" in
    dont_ask) perm_args=(--permission-mode dontAsk) ;;
    accept_edits) perm_args=(--permission-mode acceptEdits) ;;
    always_allow) perm_args=(--dangerously-skip-permissions) ;;
    *)
      print -r -- '{"is_error":true,"error":"workbuddy adapter does not support this permission mode","usage_source":"unknown"}'
      return 2
      ;;
  esac

  local -a args
  args=(-p --output-format json "${perm_args[@]}")
  [[ -n "${AD_RESUME_SESSION:-}" ]] && args+=(--resume "$AD_RESUME_SESSION")
  [[ -n "$AD_MODEL" ]] && args+=(--model "$AD_MODEL")
  [[ -n "$AD_EFFORT" ]] && args+=(--effort "$AD_EFFORT")
  [[ -n "$AD_MAX_TURNS" ]] && args+=(--max-turns "$AD_MAX_TURNS")

  if (( ${AD_DRY_RUN:-0} )); then
    WORKBUDDY_DRY_BIN="$bin" WORKBUDDY_DRY_CWD="$AD_CWD" WORKBUDDY_DRY_PERM="$AD_PERM" \
    WORKBUDDY_DRY_RESUME="${AD_RESUME_SESSION:-}" \
    WORKBUDDY_DRY_BASE="${CODEBUDDY_BASE_URL:-https://www.codebuddy.cn/v2}" \
    WORKBUDDY_DRY_PROMPT="$AD_PROMPT" WORKBUDDY_DRY_MODEL="$AD_MODEL" \
    WORKBUDDY_DRY_EFFORT="$AD_EFFORT" WORKBUDDY_DRY_MAX_TURNS="$AD_MAX_TURNS" \
    python3 -I -c '
import json, os
e = os.environ
cmd = [e["WORKBUDDY_DRY_BIN"], "-p", "--output-format", "json"]
perm = e.get("WORKBUDDY_DRY_PERM")
if perm == "dont_ask":
    cmd += ["--permission-mode", "dontAsk"]
elif perm == "accept_edits":
    cmd += ["--permission-mode", "acceptEdits"]
elif perm == "always_allow":
    cmd += ["--dangerously-skip-permissions"]
if e.get("WORKBUDDY_DRY_RESUME"):
    cmd += ["--resume", e["WORKBUDDY_DRY_RESUME"]]
if e.get("WORKBUDDY_DRY_MODEL"):
    cmd += ["--model", e["WORKBUDDY_DRY_MODEL"]]
if e.get("WORKBUDDY_DRY_EFFORT"):
    cmd += ["--effort", e["WORKBUDDY_DRY_EFFORT"]]
if e.get("WORKBUDDY_DRY_MAX_TURNS"):
    cmd += ["--max-turns", e["WORKBUDDY_DRY_MAX_TURNS"]]
print(json.dumps({"dry_run": True, "agent": "workbuddy", "command": cmd,
                  "base_url": e.get("WORKBUDDY_DRY_BASE"),
                  "stdin": e.get("WORKBUDDY_DRY_PROMPT", ""),
                  "model": e.get("WORKBUDDY_DRY_MODEL") or None,
                  "reasoning_effort": e.get("WORKBUDDY_DRY_EFFORT") or None,
                  "resume_session": e.get("WORKBUDDY_DRY_RESUME") or None,
                  "cwd": e.get("WORKBUDDY_DRY_CWD"), "permission_mode": e.get("WORKBUDDY_DRY_PERM")},
                 ensure_ascii=False))
'
    return $?
  fi

  local prompt_file tmp err rc start_ms end_ms norm_rc
  prompt_file="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-workbuddy.prompt.XXXXXX")" || {
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  tmp="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-workbuddy.out.XXXXXX")" || {
    rm -f "$prompt_file"
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  err="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-workbuddy.err.XXXXXX")" || {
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
  ( cd "$AD_CWD" && env CODEBUDDY_BASE_URL="${CODEBUDDY_BASE_URL:-https://www.codebuddy.cn/v2}" "$bin" "${args[@]}" < "$prompt_file" ) >"$tmp" 2>"$err"
  rc=$?
  end_ms="$(python3 -I -c 'import time; print(int(time.time() * 1000))')"

  WORKBUDDY_RC="$rc" WORKBUDDY_START_MS="$start_ms" WORKBUDDY_END_MS="$end_ms" \
  python3 -I - "$tmp" "$err" <<'PY'
import json, os, sys

out_path, err_path = sys.argv[1], sys.argv[2]
rc = int(os.environ.get("WORKBUDDY_RC", "0") or 0)
text = open(out_path, encoding="utf-8", errors="replace").read()
err_text = open(err_path, encoding="utf-8", errors="replace").read()

raw = None
messages = []
try:
    doc = json.loads(text.strip())
except Exception:
    doc = None
if isinstance(doc, list):
    messages = [m for m in doc if isinstance(m, dict)]
elif isinstance(doc, dict):
    messages = [doc]
else:
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            ev = json.loads(line)
        except Exception:
            continue
        if isinstance(ev, dict):
            messages.append(ev)
for m in messages:
    if m.get("type") == "result":
        raw = m

if raw is None:
    tail = (err_text.strip().splitlines() or [""])[-1][:300]
    out = {
        "is_error": True,
        "result": None,
        "error": "codebuddy produced no JSON result (exit %d)%s" % (rc, (": " + tail) if tail else ""),
        "usage_source": "unknown",
    }
    print(json.dumps(out, ensure_ascii=False))
    sys.exit(0)

errors = raw.get("errors")
err_msg = None
if isinstance(errors, list) and errors:
    err_msg = "; ".join(str(e) for e in errors)[:1000]
elif isinstance(errors, str) and errors:
    err_msg = errors[:1000]
err_obj = raw.get("error") if isinstance(raw.get("error"), dict) else {}
msg = err_obj.get("message")
if isinstance(msg, str) and msg:
    if err_msg is None:
        err_msg = msg[:1000]
    elif str(msg)[:1000] not in err_msg:
        err_msg = "%s: %s" % (err_msg, msg[:1000])
code = err_obj.get("code")
if code is None:
    code = raw.get("code")
if code is None:
    code = raw.get("error_code")
if err_msg and code is not None and str(code) not in err_msg:
    err_msg = "%s (code %s)" % (err_msg, code)
if err_msg is None and code is not None:
    err_msg = "code %s" % code

subtype = raw.get("subtype") if isinstance(raw.get("subtype"), str) else None
is_error = bool(raw.get("is_error")) or raw.get("ok") is False or (subtype is not None and subtype != "success")
if rc != 0 and not is_error:
    is_error = True
if is_error and not err_msg:
    err_msg = ("codebuddy exited %d" % rc) if rc != 0 else (subtype or "codebuddy reported error")

def num(value):
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else None

start_ms = int(os.environ.get("WORKBUDDY_START_MS", "0") or 0)
end_ms = int(os.environ.get("WORKBUDDY_END_MS", "0") or 0)
wall_ms = end_ms - start_ms if start_ms and end_ms >= start_ms else None

def msg_ts_ms(m):
    ts = m.get("timestamp")
    if isinstance(ts, bool):
        return None
    if isinstance(ts, (int, float)):
        if ts != ts or ts in (float("inf"), float("-inf")):
            return None
        value = int(ts)
        return value * 1000 if 0 < value < 100_000_000_000 else value
    if isinstance(ts, str) and ts:
        if ts.isdigit():
            value = int(ts)
            return value * 1000 if 0 < value < 100_000_000_000 else value
        try:
            from datetime import datetime, timezone
            parsed = datetime.fromisoformat(ts.replace("Z", "+00:00"))
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=timezone.utc)
            return int(parsed.timestamp() * 1000)
        except Exception:
            return None
    return None

def in_run(m):
    if not start_ms:
        return True
    ts = msg_ts_ms(m)
    return ts is not None and ts >= start_ms

credits = None
models = set()
for m in messages:
    if m.get("role") != "assistant" and m.get("type") != "assistant":
        continue
    if not in_run(m):
        continue
    pd = m.get("providerData") if isinstance(m.get("providerData"), dict) else {}
    ru = pd.get("rawUsage") if isinstance(pd.get("rawUsage"), dict) else {}
    c = num(ru.get("credit"))
    if c is not None:
        credits = (credits or 0) + c
    for key in ("model", "requestModelId"):
        val = pd.get(key)
        if isinstance(val, str) and val:
            models.add(val)
            break

cost = num(raw.get("total_cost_usd"))
duration_ms = num(raw.get("duration_ms"))
if duration_ms is None:
    duration_ms = wall_ms

out = {
    "is_error": bool(is_error),
    "result": raw.get("result") if isinstance(raw.get("result"), str) else None,
    "error": err_msg,
    "error_code": code if isinstance(code, (str, int)) and not isinstance(code, bool) else None,
    "subtype": subtype,
    "stop_reason": raw.get("stop_reason") if isinstance(raw.get("stop_reason"), str) else None,
    "num_turns": num(raw.get("num_turns")),
    "duration_ms": duration_ms,
    "duration_api_ms": num(raw.get("duration_api_ms")),
    "credits": credits,
    "credits_scope": "run",
    "cost_usd": cost,
    "usage_source": "reported" if credits is not None else "unknown",
    "models": sorted(models),
    "session_id": raw.get("session_id") if isinstance(raw.get("session_id"), str) and raw.get("session_id") else None,
}
print(json.dumps(out, ensure_ascii=False))
PY
  norm_rc=$?
  if (( norm_rc != 0 )); then
    cat "$err" >&2
    rm -f "$prompt_file" "$tmp" "$err"
    print -r -- '{"is_error":true,"error":"workbuddy output normalization failed","usage_source":"unknown"}'
    return 1
  fi
  rm -f "$prompt_file" "$tmp" "$err"
  return $rc
}
