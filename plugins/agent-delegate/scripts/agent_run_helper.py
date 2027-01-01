#!/usr/bin/env python3
# Python helper CLI for scripts/agent-run: prompt-file validation, attempt parsing, and record assembly.
# Standard library only; invoked as `python3 -I scripts/agent_run_helper.py <command> ...`.
import datetime, json, math, os, random, re, stat, sys


def cmd_prompt(argv):
    raw, invoke, tmpdir = argv
    limit = 4 * 1024 * 1024
    home = os.path.realpath(os.path.expanduser("~"))

    def safe_root(root):
        root = os.path.realpath(root)
        if root == os.sep:
            return None
        try:
            if os.path.commonpath([home, root]) == root:
                return None
        except ValueError:
            return None
        return root

    # Claude Code's Bash sandbox exports the caller's temp dir as CLAUDE_CODE_TMPDIR /
    # CLAUDE_TMPDIR; the exempt runner may see a different TMPDIR.
    roots = []
    for candidate in (invoke, tmpdir, os.environ.get("CLAUDE_CODE_TMPDIR"), os.environ.get("CLAUDE_TMPDIR")):
        if candidate:
            root = safe_root(candidate)
            if root and root not in roots:
                roots.append(root)
    if not roots:
        sys.exit(1)
    resolved = os.path.realpath(raw)
    try:
        if not any(os.path.commonpath([resolved, r]) == r for r in roots):
            sys.exit(1)
        st = os.stat(resolved)
    except (OSError, ValueError):
        sys.exit(1)
    if not stat.S_ISREG(st.st_mode) or st.st_size > limit or st.st_uid != os.getuid():
        sys.exit(1)
    try:
        fd = os.open(resolved, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    except OSError:
        sys.exit(1)
    try:
        fst = os.fstat(fd)
        if (fst.st_dev, fst.st_ino) != (st.st_dev, st.st_ino):
            sys.exit(1)
        chunks = []
        remaining = limit + 1
        while remaining > 0:
            chunk = os.read(fd, remaining)
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
    finally:
        os.close(fd)
    data = b"".join(chunks)
    if len(data) > limit:
        sys.exit(1)
    sys.stdout.buffer.write(data)

def cmd_attempt(argv):
    out_path, attempts_path, meta_path = argv
    text = open(out_path, encoding="utf-8", errors="replace").read().strip()
    parsed = None
    for line in reversed(text.splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                cand = json.loads(line)
            except Exception:
                continue
            if isinstance(cand, dict):
                parsed = cand
                break
    rc = int(os.environ.get("AG_ATTEMPT_RC", "0") or 0)
    worked = False
    if parsed is None:
        ok = False
        err = "adapter produced no JSON object"
        sid = None
    else:
        is_err = bool(parsed.get("is_error"))
        if rc != 0 and not is_err:
            is_err = True
        ok = (not is_err) and rc == 0
        err = parsed.get("error") if isinstance(parsed.get("error"), str) and parsed.get("error") else None
        if not ok and err is None:
            err = ("adapter exited with %d" % rc) if rc else "adapter reported an error"
        sid = parsed.get("session_id") if isinstance(parsed.get("session_id"), str) and parsed.get("session_id") else None
        turns = parsed.get("num_turns")
        stop = parsed.get("stop_reason")
        worked = (
            (isinstance(parsed.get("result"), str) and bool(parsed.get("result")))
            or (isinstance(turns, (int, float)) and not isinstance(turns, bool) and turns > 0)
            or (isinstance(stop, str) and bool(stop))
        )
    code = parsed.get("error_code") if isinstance(parsed, dict) else None
    rate_text = " ".join(x for x in (
        None if ok else err,
        str(code) if code is not None and not isinstance(code, bool) else None,
    ) if x)
    rate_limited = bool(re.search(r"(?i)(\b429\b|\b529\b|too many requests|rate[-_ ]?limit|free.?usage.?limit|usage limit|quota|overloaded|retry[-_ ]?after)", rate_text))
    retry_after = ""
    m = re.search(r"(?i)retry[-_ ]?after\s*[:=]?\s*(\d+(?:\.\d+)?)", rate_text)
    if m:
        retry_after = m.group(1)
        rate_limited = True
    rl_count = 0
    delay = ""
    if not ok and rate_limited:
        rl_count = int(os.environ.get("AG_RL_PREV", "0") or 0) + 1
        if retry_after:
            delay = ("stop " + retry_after) if float(retry_after) > 60.0 else ("%.2f" % float(retry_after))
        else:
            try:
                base = float(os.environ.get("AG_BACKOFF_BASE", "1"))
            except ValueError:
                base = 1.0
            if not math.isfinite(base) or base < 0:
                base = 1.0
            delay = "%.2f" % min(base * (2 ** (rl_count - 1)) * (1 + random.random() * 0.5), 60.0)
    with open(attempts_path, "a", encoding="utf-8") as f:
        f.write(json.dumps({"model": os.environ.get("AG_ATTEMPT_MODEL", ""), "ok": ok, "error": err}, ensure_ascii=False) + "\n")
    with open(meta_path, "w", encoding="utf-8") as f:
        f.write((sid or "") + "\n" + (err or "").replace("\n", " ") + "\n" + str(rl_count) + "\n" + delay + "\n")
    sys.exit(0 if ok else (1 if worked else 3))

def cmd_record(argv):

    out_path, log_path = argv
    text = open(out_path, encoding="utf-8", errors="replace").read().strip()
    parsed = None
    for line in reversed(text.splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                cand = json.loads(line)
            except Exception:
                continue
            if isinstance(cand, dict):
                parsed = cand
                break
    if parsed is None:
        parsed = {"is_error": True, "error": "adapter produced no JSON object", "usage_source": "unknown"}

    defaults = {
        "is_error": True, "result": None, "error": None, "error_code": None,
        "subtype": None, "stop_reason": None, "num_turns": None,
        "duration_ms": None, "duration_api_ms": None, "credits": None,
        "credits_scope": "run",
        "cost_usd": None, "usage_source": "unknown", "models": [], "session_id": None,
    }
    for k, v in defaults.items():
        parsed.setdefault(k, v)

    rc = int(os.environ.get("AG_RC", "0") or 0)
    if rc != 0 and not parsed.get("is_error"):
        parsed["is_error"] = True
        if not parsed.get("error"):
            parsed["error"] = "adapter exited with %d" % rc
    is_error = bool(parsed.get("is_error"))
    ok = (not is_error) and rc == 0

    resumed = bool(os.environ.get("AG_RESUME_SESSION"))
    session_file_env = os.environ.get("AG_SESSION_FILE", "")
    prev_doc = {}
    if session_file_env:
        try:
            prev_doc = json.load(open(session_file_env, encoding="utf-8"))
        except Exception:
            prev_doc = {}
    if not isinstance(prev_doc, dict):
        prev_doc = {}
    previous_total = prev_doc.get("credits_total")
    if not isinstance(previous_total, (int, float)) or isinstance(previous_total, bool):
        previous_total = None
    raw_credits = parsed.get("credits")
    if not isinstance(raw_credits, (int, float)) or isinstance(raw_credits, bool):
        raw_credits = None
    if parsed.get("credits_scope") == "session" and raw_credits is not None:
        if not resumed:
            credits_run = raw_credits
        elif previous_total is not None and raw_credits >= previous_total:
            credits_run = raw_credits - previous_total
        else:
            credits_run = None
    else:
        credits_run = raw_credits

    rec = {
        **parsed,
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "agent": os.environ.get("AG_AGENT", ""),
        "label": os.environ.get("AG_LABEL") or None,
        "model": os.environ.get("AG_MODEL") or None,
        "reasoning_effort": os.environ.get("AG_EFFORT") or None,
        "cwd": os.environ.get("AG_CWD", ""),
        "permission_mode": os.environ.get("AG_PERM") or None,
        "prompt_preview": os.environ.get("AG_PREVIEW", ""),
        "exit_code": rc,
        "ok": ok,
        "session_key": os.environ.get("AG_SESSION_KEY") or None,
        "resumed": resumed,
        "credits_run": credits_run,
        "run_id": os.environ.get("AG_RUN_ID") or None,
    }
    if os.environ.get("AG_REQUESTED_AGENT") == "auto":
        rec["requested_agent"] = "auto"
        rec["selection_reason"] = os.environ.get("AG_SELECTION_REASON") or None

    raw_attempts = ""
    try:
        raw_attempts = open(os.environ.get("AG_ATTEMPTS_FILE", ""), encoding="utf-8").read()
    except Exception:
        pass
    attempts = []
    for line in raw_attempts.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            item = json.loads(line)
        except Exception:
            continue
        if isinstance(item, dict):
            attempts.append(item)
    if len(attempts) > 1:
        rec["attempted_models"] = attempts

    print(json.dumps(rec, ensure_ascii=False, indent=2))

    log_rec = rec
    if os.environ.get("AGENT_DELEGATE_LOG_CONTENT") != "1":
        log_rec = {k: v for k, v in rec.items() if k not in ("prompt_preview", "result", "error")}
        if isinstance(log_rec.get("attempted_models"), list):
            log_rec["attempted_models"] = [
                {k: v for k, v in item.items() if k != "error"} if isinstance(item, dict) else item
                for item in log_rec["attempted_models"]
            ]
    try:
        state_dir = os.path.dirname(log_path) or "."
        os.makedirs(state_dir, mode=0o700, exist_ok=True)
        try:
            os.chmod(state_dir, 0o700)
        except OSError:
            pass
        fd = os.open(log_path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            pass
        with os.fdopen(fd, "a", encoding="utf-8") as f:
            f.write(json.dumps(log_rec, ensure_ascii=False) + "\n")
    except OSError as exc:
        sys.stderr.write("agent-run: cannot write state log %s: %s\n" % (log_path, exc))
        sys.stderr.write("agent-run: hint: inside Claude Code's Bash sandbox the runner command must be one bare line starting with the runner path (no prefix, pipe, `;` or embedded newlines; pass the prompt with --prompt-file)\n")

    session_file = os.environ.get("AG_SESSION_FILE", "")
    session_key = os.environ.get("AG_SESSION_KEY", "")
    sid = rec.get("session_id") if isinstance(rec.get("session_id"), str) and rec.get("session_id") else None
    if session_file and session_key and sid:
        try:
            sdir = os.path.dirname(session_file)
            os.makedirs(sdir, mode=0o700, exist_ok=True)
            state_dir = os.path.dirname(os.path.dirname(sdir))
            for d in (state_dir, os.path.dirname(sdir), sdir):
                if os.path.isdir(d):
                    try:
                        os.chmod(d, 0o700)
                    except OSError:
                        pass
            runs = 1
            if isinstance(prev_doc.get("runs"), int):
                runs = prev_doc["runs"] + 1
            credits_total = raw_credits if parsed.get("credits_scope") == "session" and raw_credits is not None else previous_total
            doc = {
                "session_id": sid,
                "agent": rec.get("agent", ""),
                "cwd": rec.get("cwd", ""),
                "updated_ts": rec.get("ts", ""),
                "runs": runs,
                "credits_total": credits_total,
            }
            tmp = session_file + ".tmp.%d" % os.getpid()
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                os.fchmod(fd, 0o600)
            except OSError:
                pass
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(json.dumps(doc, ensure_ascii=False, indent=2) + "\n")
            os.replace(tmp, session_file)
            try:
                os.chmod(session_file, 0o600)
            except OSError:
                pass
        except OSError as exc:
            sys.stderr.write("agent-run: cannot write session state %s: %s\n" % (session_file, exc))

    sys.exit(0 if ok else 1)

def main(argv):
    if len(argv) < 2:
        sys.stderr.write("usage: agent_run_helper.py prompt|attempt|record ...\n")
        return 2
    cmd, args = argv[1], argv[2:]
    if cmd == "prompt" and len(args) == 3:
        cmd_prompt(args)
    elif cmd == "attempt" and len(args) == 3:
        cmd_attempt(args)
    elif cmd == "record" and len(args) == 2:
        cmd_record(args)
    else:
        sys.stderr.write("agent_run_helper.py: bad command or argument count\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
