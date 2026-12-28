# qoder adapter for scripts/agent-run (sourced, not executed directly).
# Drives Qoder CLI CN (`qoderclicn`, bundled with QwenWorkCN) in headless -p mode.
adapter_name="qoder"
adapter_default_model="DeepSeek-Flash"
adapter_default_effort="high"
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits dont_ask)

adapter_bin() {
  local b="${QODERCLICN_BIN:-}"
  if [[ -n "$b" ]]; then
    [[ -x "$b" ]] || return 1
    print -r -- "$b"
    return 0
  fi
  local c
  for c in "/Applications/QwenWorkCN.app/Contents/Resources/bin/qoderclicn" \
           "$HOME/Applications/QwenWorkCN.app/Contents/Resources/bin/qoderclicn"; do
    if [[ -x "$c" ]]; then
      print -r -- "$c"
      return 0
    fi
  done
  for c in qoderclicn qodercn; do
    if command -v -- "$c" >/dev/null 2>&1; then
      command -v -- "$c"
      return 0
    fi
  done
  return 1
}

adapter_list_models() {
  local bin
  bin="$(adapter_bin)" || {
    print -u2 -- "qoder: qoderclicn not found; install QwenWorkCN or set QODERCLICN_BIN"
    return 127
  }
  "$bin" --list-models 2>/dev/null
}

adapter_run() {
  local bin
  if ! bin="$(adapter_bin)"; then
    print -r -- '{"is_error":true,"error":"qoderclicn not found; install QwenWorkCN or set QODERCLICN_BIN","usage_source":"unknown"}'
    return 127
  fi

  if (( ${AD_DRY_RUN:-0} )); then
    AD_DRY_BIN="$bin" AD_PROMPT="$AD_PROMPT" AD_MODEL="$AD_MODEL" AD_EFFORT="$AD_EFFORT" \
    AD_CWD="$AD_CWD" AD_PERM="$AD_PERM" AD_MAX_TURNS="$AD_MAX_TURNS" \
    AD_RESUME_SESSION="${AD_RESUME_SESSION:-}" python3 -I -c '
import json, os
e = os.environ
cmd = [e["AD_DRY_BIN"], "-p", e["AD_PROMPT"], "-o", "json", "-w", e["AD_CWD"], "--permission-mode", e["AD_PERM"]]
if e.get("AD_RESUME_SESSION"): cmd += ["-r", e["AD_RESUME_SESSION"]]
if e.get("AD_MODEL"): cmd += ["-m", e["AD_MODEL"]]
if e.get("AD_EFFORT"): cmd += ["--reasoning-effort", e["AD_EFFORT"]]
if e.get("AD_MAX_TURNS"): cmd += ["--max-turns", e["AD_MAX_TURNS"]]
print(json.dumps({"dry_run": True, "agent": "qoder", "command": cmd,
                  "model": e.get("AD_MODEL") or None,
                  "reasoning_effort": e.get("AD_EFFORT") or None,
                  "resume_session": e.get("AD_RESUME_SESSION") or None,
                  "cwd": e.get("AD_CWD"), "permission_mode": e.get("AD_PERM")},
                 ensure_ascii=False))
'
    return $?
  fi

  local -a args
  args=(-p "$AD_PROMPT" -o json -w "$AD_CWD" --permission-mode "$AD_PERM")
  [[ -n "${AD_RESUME_SESSION:-}" ]] && args+=(-r "$AD_RESUME_SESSION")
  [[ -n "$AD_MODEL" ]] && args+=(-m "$AD_MODEL")
  [[ -n "$AD_EFFORT" ]] && args+=(--reasoning-effort "$AD_EFFORT")
  [[ -n "$AD_MAX_TURNS" ]] && args+=(--max-turns "$AD_MAX_TURNS")

  local tmp err rc
  tmp="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-qoder.out.XXXXXX")" || {
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  err="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-qoder.err.XXXXXX")" || {
    rm -f "$tmp"
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  tmp="${tmp:A}"
  err="${err:A}"
  local _f tmp_args=""
  for _f in "$tmp" "$err"; do tmp_args+=" ${(q)_f}"; done
  trap "rm -f --${tmp_args}" EXIT
  trap "rm -f --${tmp_args}; exit 130" INT
  trap "rm -f --${tmp_args}; exit 143" TERM
  trap "rm -f --${tmp_args}; exit 129" HUP

  "$bin" "${args[@]}" >"$tmp" 2>"$err"
  rc=$?

  QODER_RC="$rc" python3 -I - "$tmp" "$err" <<'PY'
import json, os, sys

out_path, err_path = sys.argv[1], sys.argv[2]
rc = int(os.environ.get("QODER_RC", "0") or 0)
text = open(out_path, encoding="utf-8", errors="replace").read()
err_text = open(err_path, encoding="utf-8", errors="replace").read()

raw = None
for line in reversed(text.splitlines()):
    line = line.strip()
    if line.startswith("{"):
        try:
            cand = json.loads(line)
        except Exception:
            continue
        if isinstance(cand, dict):
            raw = cand
            break

if raw is None:
    tail = (err_text.strip().splitlines() or [""])[-1][:300]
    out = {
        "is_error": True,
        "result": None,
        "error": "qoderclicn produced no JSON result (exit %d)%s" % (rc, (": " + tail) if tail else ""),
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
code = raw.get("error_code")
if err_msg and code is not None:
    err_msg = "%s (error_code %s)" % (err_msg, code)
if err_msg is None and code is not None:
    err_msg = "error_code %s" % code

subtype = raw.get("subtype") if isinstance(raw.get("subtype"), str) else None
is_error = bool(raw.get("is_error")) or (subtype is not None and subtype != "success")
if rc != 0 and not is_error:
    is_error = True
if is_error and not err_msg:
    err_msg = ("qoderclicn exited %d" % rc) if rc != 0 else (subtype or "qoderclicn reported error")

credits = raw.get("total_credits")
if not isinstance(credits, (int, float)) or isinstance(credits, bool):
    credits = None
cost = raw.get("total_cost_usd")
if not isinstance(cost, (int, float)) or isinstance(cost, bool):
    cost = None
usage = raw.get("modelUsage")
models = sorted(usage.keys()) if isinstance(usage, dict) else []

def num(key):
    val = raw.get(key)
    return val if isinstance(val, (int, float)) and not isinstance(val, bool) else None

out = {
    "is_error": is_error,
    "result": raw.get("result") if isinstance(raw.get("result"), str) else None,
    "error": err_msg,
    "error_code": code if isinstance(code, (int, str)) else None,
    "subtype": subtype,
    "stop_reason": raw.get("stop_reason") if isinstance(raw.get("stop_reason"), str) else None,
    "num_turns": num("num_turns"),
    "duration_ms": num("duration_ms"),
    "duration_api_ms": num("duration_api_ms"),
    "credits": credits,
    "credits_scope": "session",
    "cost_usd": cost,
    "usage_source": "reported" if credits is not None else "unknown",
    "models": models,
    "session_id": raw.get("session_id") if isinstance(raw.get("session_id"), str) else None,
}
print(json.dumps(out, ensure_ascii=False))
PY
  norm_rc=$?
  cat "$err" >&2
  rm -f "$tmp" "$err"
  if (( norm_rc != 0 )); then
    print -r -- '{"is_error":true,"error":"qoder output normalization failed","usage_source":"unknown"}'
    return 1
  fi
  return $rc
}
