# doubao adapter for scripts/agent-run (sourced, not executed directly).
# Drives the official Doubao CLI (@bytedance/doubao-cli, `doubao`) in headless -p mode.
adapter_name="doubao"
adapter_default_model="person-deepseek-v4-1-flash-261017"
adapter_default_effort="high"
adapter_default_permission="ask_risky"
adapter_allowed_permissions=(ask_risky always_allow)

adapter_bin() {
  local b="${DOUBAO_BIN:-}"
  if [[ -n "$b" ]]; then
    [[ -x "$b" ]] || return 1
    print -r -- "$b"
    return 0
  fi
  local c
  for c in "${HOME}/Library/Application Support/doubao_cli/app/current/doubao" \
           "${XDG_DATA_HOME:-$HOME/.local/share}/doubao_cli/app/current/doubao" \
           "${LOCALAPPDATA:-$HOME/AppData/Local}/doubao_cli/app/current/doubao.exe"; do
    if [[ -x "$c" ]]; then
      print -r -- "$c"
      return 0
    fi
  done
  if command -v -- doubao >/dev/null 2>&1; then
    command -v -- doubao
    return 0
  fi
  return 1
}

adapter_list_models() {
  local bin
  bin="$(adapter_bin)" || {
    print -u2 -- "doubao: doubao CLI not found; install @bytedance/doubao-cli or set DOUBAO_BIN"
    return 127
  }
  bin="${bin:A}"
  local out err rc
  out="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-doubao-models.out.XXXXXX")" || {
    print -u2 -- "doubao: mktemp failed"
    return 1
  }
  err="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-doubao-models.err.XXXXXX")" || {
    rm -f "$out"
    print -u2 -- "doubao: mktemp failed"
    return 1
  }
  out="${out:A}"
  err="${err:A}"
  local _f tmp_args=""
  for _f in "$out" "$err"; do tmp_args+=" ${(q)_f}"; done
  trap "rm -f --${tmp_args}" EXIT
  trap "rm -f --${tmp_args}; exit 130" INT
  trap "rm -f --${tmp_args}; exit 143" TERM
  trap "rm -f --${tmp_args}; exit 129" HUP
  "$bin" model list --json >"$out" 2>"$err"
  rc=$?
  python3 -I - "$out" "$err" "$rc" <<'PY'
import json, sys

out_path, err_path, rc = sys.argv[1], sys.argv[2], int(sys.argv[3] or 0)
text = open(out_path, encoding="utf-8", errors="replace").read()
err_text = open(err_path, encoding="utf-8", errors="replace").read()

raw = None
fallback = None
for line in reversed(text.splitlines()):
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        cand = json.loads(line)
    except Exception:
        continue
    if not isinstance(cand, dict):
        continue
    if fallback is None:
        fallback = cand
    if cand.get("type") == "result":
        raw = cand
        break
if raw is None:
    raw = fallback

if raw is None:
    tail = (err_text.strip().splitlines() or [""])[-1][:300]
    print("doubao: model list produced no JSON (exit %d)%s" % (rc, (": " + tail) if tail else ""), file=sys.stderr)
    sys.exit(1)

errors = raw.get("errors")
err_obj = raw.get("error") if isinstance(raw.get("error"), dict) else {}
subtype = raw.get("subtype") if isinstance(raw.get("subtype"), str) else None
if raw.get("ok") is False or raw.get("is_error") is True or (subtype is not None and subtype != "success") or rc != 0 or errors:
    msg = "; ".join(str(e) for e in errors) if isinstance(errors, list) else (str(errors) if errors else "")
    if not msg and isinstance(err_obj.get("message"), str):
        msg = err_obj["message"]
    code = err_obj.get("code") or raw.get("code")
    if not msg:
        msg = ("model list failed (exit %d)" % rc) if rc != 0 else (subtype or "model list reported error")
    if code is not None and str(code) not in msg:
        msg = "%s (code %s)" % (msg, code)
    print("doubao: %s" % msg, file=sys.stderr)
    sys.exit(1)

models = ((raw.get("result") or {}).get("models")) or []
for m in models:
    if not isinstance(m, dict):
        continue
    mid = str(m.get("id") or "")
    if not mid:
        continue
    name = str(m.get("name") or mid)
    default = " (default)" if m.get("is_default") else ""
    efforts = ",".join(str(e) for e in (m.get("efforts") or []))
    print("%s\t%s%s\tefforts: %s" % (mid, name, default, efforts or "none"))
PY
  local norm_rc=$?
  rm -f "$out" "$err"
  return $norm_rc
}

adapter_run() {
  local bin
  if ! bin="$(adapter_bin)"; then
    print -r -- '{"is_error":true,"error":"doubao CLI not found; install @bytedance/doubao-cli or set DOUBAO_BIN","usage_source":"unknown"}'
    return 127
  fi
  bin="${bin:A}"

  if [[ -n "$AD_MAX_TURNS" ]]; then
    print -r -- '{"is_error":true,"error":"doubao adapter does not support -t; doubao runs a task to completion","usage_source":"unknown"}'
    return 2
  fi

  local -a args
  args=(-C "$AD_CWD")
  [[ -n "${AD_RESUME_SESSION:-}" ]] && args+=(--resume "$AD_RESUME_SESSION")
  args+=(-p - --permission-mode "$AD_PERM" --output-format json)
  [[ -n "$AD_MODEL" ]] && args+=(--model "$AD_MODEL")
  [[ -n "$AD_EFFORT" ]] && args+=(--effort "$AD_EFFORT")

  if (( ${AD_DRY_RUN:-0} )); then
    DOUBAO_DRY_BIN="$bin" DOUBAO_DRY_CWD="$AD_CWD" DOUBAO_DRY_PERM="$AD_PERM" \
    DOUBAO_DRY_RESUME="${AD_RESUME_SESSION:-}" DOUBAO_DRY_PROMPT="$AD_PROMPT" \
    DOUBAO_DRY_MODEL="$AD_MODEL" DOUBAO_DRY_EFFORT="$AD_EFFORT" \
    python3 -I -c '
import json, os
e = os.environ
cmd = [e["DOUBAO_DRY_BIN"], "-C", e["DOUBAO_DRY_CWD"]]
if e.get("DOUBAO_DRY_RESUME"):
    cmd += ["--resume", e["DOUBAO_DRY_RESUME"]]
cmd += ["-p", "-", "--permission-mode", e["DOUBAO_DRY_PERM"], "--output-format", "json"]
if e.get("DOUBAO_DRY_MODEL"):
    cmd += ["--model", e["DOUBAO_DRY_MODEL"]]
if e.get("DOUBAO_DRY_EFFORT"):
    cmd += ["--effort", e["DOUBAO_DRY_EFFORT"]]
print(json.dumps({"dry_run": True, "agent": "doubao", "command": cmd,
                  "stdin": e.get("DOUBAO_DRY_PROMPT", ""),
                  "model": e.get("DOUBAO_DRY_MODEL") or None,
                  "reasoning_effort": e.get("DOUBAO_DRY_EFFORT") or None,
                  "resume_session": e.get("DOUBAO_DRY_RESUME") or None,
                  "cwd": e.get("DOUBAO_DRY_CWD"), "permission_mode": e.get("DOUBAO_DRY_PERM")},
                 ensure_ascii=False))
'
    return $?
  fi

  local prompt_file tmp err rc start_ms end_ms norm_rc
  prompt_file="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-doubao.prompt.XXXXXX")" || {
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  tmp="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-doubao.out.XXXXXX")" || {
    rm -f "$prompt_file"
    print -r -- '{"is_error":true,"error":"mktemp failed","usage_source":"unknown"}'
    return 1
  }
  err="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-doubao.err.XXXXXX")" || {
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

  DOUBAO_RC="$rc" DOUBAO_START_MS="$start_ms" DOUBAO_END_MS="$end_ms" \
  python3 -I - "$tmp" "$err" <<'PY'
import json, os, sys

out_path, err_path = sys.argv[1], sys.argv[2]
rc = int(os.environ.get("DOUBAO_RC", "0") or 0)
text = open(out_path, encoding="utf-8", errors="replace").read()
err_text = open(err_path, encoding="utf-8", errors="replace").read()

raw = None
fallback = None
for line in reversed(text.splitlines()):
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        cand = json.loads(line)
    except Exception:
        continue
    if not isinstance(cand, dict):
        continue
    if fallback is None:
        fallback = cand
    if cand.get("type") == "result":
        raw = cand
        break
if raw is None:
    raw = fallback

if raw is None:
    tail = (err_text.strip().splitlines() or [""])[-1][:300]
    out = {
        "is_error": True,
        "result": None,
        "error": "doubao produced no JSON result (exit %d)%s" % (rc, (": " + tail) if tail else ""),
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
code = err_obj.get("code")
if code is None:
    code = raw.get("code")
if code is None:
    code = raw.get("error_code")
msg = err_obj.get("message")
if isinstance(msg, str) and msg:
    if err_msg is None:
        err_msg = msg[:1000]
    elif code is not None and str(code) not in err_msg:
        err_msg = "%s: %s" % (err_msg, msg[:1000])
if err_msg and code is not None and str(code) not in err_msg:
    err_msg = "%s (code %s)" % (err_msg, code)
if err_msg is None and code is not None:
    err_msg = "code %s" % code

subtype = raw.get("subtype") if isinstance(raw.get("subtype"), str) else None
is_error = bool(raw.get("is_error")) or raw.get("ok") is False or (subtype is not None and subtype != "success")
if rc != 0 and not is_error:
    is_error = True
if is_error and not err_msg:
    if rc != 0:
        err_msg = "doubao exited %d" % rc
    else:
        err_msg = subtype or "doubao reported error"

result = None
res = raw.get("result")
if isinstance(res, dict):
    content = res.get("content")
    if isinstance(content, str):
        result = content
    elif isinstance(res.get("text"), str):
        result = res["text"]
elif isinstance(res, str):
    result = res

sid = raw.get("session_id") if isinstance(raw.get("session_id"), str) and raw.get("session_id") else None

start_ms = int(os.environ.get("DOUBAO_START_MS", "0") or 0)
end_ms = int(os.environ.get("DOUBAO_END_MS", "0") or 0)
duration_ms = end_ms - start_ms if start_ms and end_ms >= start_ms else None

out = {
    "is_error": bool(is_error),
    "result": result,
    "error": err_msg,
    "error_code": code if isinstance(code, (str, int)) and not isinstance(code, bool) else None,
    "subtype": subtype,
    "stop_reason": subtype,
    "num_turns": None,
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
  if (( norm_rc != 0 )); then
    cat "$err" >&2
    rm -f "$prompt_file" "$tmp" "$err"
    print -r -- '{"is_error":true,"error":"doubao output normalization failed","usage_source":"unknown"}'
    return 1
  fi
  rm -f "$prompt_file" "$tmp" "$err"
  return $rc
}
