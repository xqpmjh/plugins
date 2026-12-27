#!/usr/bin/env python3
# State helpers for scripts/agent-run: running-delegation status, credit reports, and `-a auto` selection.
# Standard library only; invoked as `python3 -I scripts/agent-state.py <command> ...`.
import argparse
import datetime
import json
import os
import re
import statistics
import sys
import tempfile
import time

DEFAULT_IDLE_SECONDS = 15.0
# Where remaining credits are visible for adapters without a balance hook (their CLIs expose none).
BALANCE_HINTS = {
    "qoder": "qoderclicn has no balance command; remaining Qoder Credits are shown in the Qoder CN app / qoder.cn usage page",
    "doubao": "doubao CLI has no quota command; the DoubaoWork desktop app (same account) shows remaining quota only in its UI",
}


def write_json_0600(path, doc, dir_mode=0o700):
    parent = os.path.dirname(path) or "."
    created = False
    if not os.path.isdir(parent):
        os.makedirs(parent, mode=dir_mode, exist_ok=True)
        created = True
    if created:
        try:
            os.chmod(parent, dir_mode)
        except OSError:
            pass
    else:
        try:
            st = os.stat(parent)
        except OSError:
            st = None
        if st is not None and st.st_uid == os.getuid() and (st.st_mode & 0o022):
            try:
                os.chmod(parent, dir_mode)
            except OSError:
                pass
    fd, tmp = tempfile.mkstemp(prefix=os.path.basename(path) + ".", suffix=".tmp", dir=parent)
    try:
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            pass
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            fd = -1
            f.write(json.dumps(doc, ensure_ascii=False) + "\n")
        os.replace(tmp, path)
    except BaseException:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def load_runs(state_dir):
    path = os.path.join(state_dir, "runs.jsonl")
    runs = []
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    rec = json.loads(line)
                except Exception:
                    continue
                if isinstance(rec, dict):
                    runs.append(rec)
    except OSError:
        pass
    return runs


def numeric(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return float(value)


def fmt_num(value):
    if value is None:
        return "n/a"
    rounded = round(float(value), 4)
    if rounded == int(rounded):
        return str(int(rounded))
    return ("%.4f" % rounded).rstrip("0").rstrip(".")


def last_run_for(runs, agent):
    last = None
    for rec in runs:
        if rec.get("agent") != agent:
            continue
        ts = rec.get("ts") if isinstance(rec.get("ts"), str) else ""
        if last is None or ts >= (last.get("ts") or ""):
            last = rec
    if last is None:
        return None
    return {
        "ts": last.get("ts"),
        "label": last.get("label"),
        "ok": last.get("ok"),
        "credits_run": numeric(last.get("credits_run")),
        "duration_ms": numeric(last.get("duration_ms")),
    }


def history_for(runs, agent):
    mine = [r for r in runs if r.get("agent") == agent]
    samples = [numeric(r.get("credits_run")) for r in mine]
    samples = [v for v in samples if v is not None]
    stats = {
        "runs": len(mine),
        "with_credits": len(samples),
        "sum_credits_run": round(sum(samples), 6) if samples else None,
        "median_credits_run": round(statistics.median(samples), 6) if samples else None,
        "p90_credits_run": round(sorted(samples)[max(0, int(-(-len(samples) * 9 // 10)) - 1)], 6) if samples else None,
        "max_credits_run": round(max(samples), 6) if samples else None,
        "last_run": last_run_for(runs, agent),
    }
    return stats


def parse_balance_file(path):
    try:
        raw = open(path, encoding="utf-8", errors="replace").read()
    except OSError as exc:
        return {"available": False, "error": "balance output unreadable: %s" % exc}
    doc = None
    for line in reversed(raw.splitlines()):
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            cand = json.loads(line)
        except Exception:
            continue
        if isinstance(cand, dict):
            doc = cand
            break
    if doc is None:
        return {"available": False, "error": "balance output was not JSON"}
    out = {"available": doc.get("available") is True}
    for key in ("remaining", "total", "used", "used_percentage"):
        if key in doc:
            out[key] = numeric(doc.get(key))
    for key in ("source", "plan", "site", "next_reset_at", "error"):
        if doc.get(key) is not None:
            out[key] = doc.get(key)
    wallets = doc.get("wallets")
    if isinstance(wallets, dict):
        out["wallets"] = {
            k: numeric(v) for k, v in wallets.items()
            if isinstance(v, (int, float)) and not isinstance(v, bool)
        }
    if not out["available"] and not out.get("error"):
        out["error"] = "balance unavailable"
    return out


def balance_for(balances_dir, agent):
    if not balances_dir:
        return {"available": False, "error": "no balance source configured for %s" % agent}
    out = parse_balance_file(os.path.join(balances_dir, agent + ".json"))
    if not out.get("available") and out.get("error") == "balance unavailable":
        out["error"] = BALANCE_HINTS.get(agent, "no balance source for %s" % agent)
    return out


def credit_estimate(stats, balance):
    out = {
        "samples": stats["with_credits"],
        "median": stats["median_credits_run"],
        "p90": stats["p90_credits_run"],
        "max": stats["max_credits_run"],
        "remaining_runs_at_median": None,
        "remaining_runs_at_p90": None,
        "enough_for_p90": None,
    }
    remaining = numeric(balance.get("remaining")) if balance.get("available") else None
    p90 = stats["p90_credits_run"]
    median = stats["median_credits_run"]
    if remaining is not None:
        if p90 and p90 > 0:
            out["remaining_runs_at_p90"] = int(remaining // p90)
            out["enough_for_p90"] = remaining >= p90
        if median and median > 0:
            out["remaining_runs_at_median"] = int(remaining // median)
    return out


def agent_report(agent, balances_dir, runs):
    stats = history_for(runs, agent)
    balance = balance_for(balances_dir, agent)
    return {
        "agent": agent,
        "balance": balance,
        "history": stats,
        "estimate": credit_estimate(stats, balance),
    }


def cmd_credits(args):
    runs = load_runs(args.state_dir)
    reports = [agent_report(a, args.balances_dir, runs) for a in args.agents]
    doc = {"agents": reports}
    if args.json:
        print(json.dumps(doc, ensure_ascii=False, indent=2))
        return 0
    for i, rep in enumerate(reports):
        if i:
            print()
        _print_credit_report(rep)
    return 0


def _print_credit_report(rep):
    print("agent: %s" % rep["agent"])
    bal = rep["balance"]
    if bal.get("available"):
        parts = []
        if bal.get("remaining") is not None:
            parts.append("%s remaining" % fmt_num(bal.get("remaining")))
        if bal.get("total") is not None:
            parts.append("total %s" % fmt_num(bal.get("total")))
        if bal.get("used") is not None:
            parts.append("used %s" % fmt_num(bal.get("used")))
        if bal.get("used_percentage") is not None:
            parts.append("%s%% used" % fmt_num(bal.get("used_percentage")))
        if bal.get("plan"):
            parts.append("plan %s" % bal["plan"])
        if bal.get("next_reset_at"):
            parts.append("resets %s" % bal["next_reset_at"])
        src = bal.get("source")
        print("  balance: %s%s" % (", ".join(parts) or "reported", " [%s]" % src if src else ""))
        wallets = bal.get("wallets") or {}
        wallet_parts = ["%s %s" % (k.replace("Balance", ""), fmt_num(v)) for k, v in wallets.items() if v is not None]
        if wallet_parts:
            print("  wallets: %s" % ", ".join(wallet_parts))
    else:
        print("  balance: unavailable (%s)" % (bal.get("error") or "unknown"))
    h = rep["history"]
    if h["with_credits"]:
        print("  history: %d runs, %d with reported credits; sum %s, median %s, p90 %s, max %s" % (
            h["runs"], h["with_credits"], fmt_num(h["sum_credits_run"]),
            fmt_num(h["median_credits_run"]), fmt_num(h["p90_credits_run"]), fmt_num(h["max_credits_run"])))
    else:
        print("  history: %d runs, 0 with reported credits (this agent's CLI does not report per-run credits)" % h["runs"])
    est = rep["estimate"]
    if est["samples"]:
        line = "  estimate: next run median %s, p90 %s (history)" % (fmt_num(est["median"]), fmt_num(est["p90"]))
        if est["remaining_runs_at_p90"] is not None:
            line += "; remaining covers ~%d runs at p90" % est["remaining_runs_at_p90"]
        print(line)
    last = h.get("last_run")
    if last:
        print("  last run: %s label=%s ok=%s credits_run=%s duration_ms=%s" % (
            last.get("ts"), last.get("label"), last.get("ok"),
            fmt_num(last.get("credits_run")), fmt_num(last.get("duration_ms"))))


def _load_running(running_dir):
    rdir = running_dir
    now = time.time()
    entries = []
    try:
        names = sorted(os.listdir(rdir))
    except OSError:
        names = []
    for name in names:
        if not name.endswith(".json"):
            continue
        path = os.path.join(rdir, name)
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                doc = json.load(f)
        except Exception:
            continue
        if not isinstance(doc, dict):
            continue
        started = numeric(doc.get("started_epoch"))
        beat = numeric(doc.get("heartbeat_epoch"))
        pid = doc.get("pid")
        interval = numeric(doc.get("heartbeat_interval_s")) or 5.0
        elapsed = max(0, int(now - started)) if started is not None else None
        beat_age = (now - beat) if beat is not None else None
        alive = _pid_alive(pid)
        stale = (not alive) or beat_age is None or beat_age > max(3 * interval, DEFAULT_IDLE_SECONDS)
        entries.append({
            "run_id": doc.get("run_id"),
            "agent": clean_text(doc.get("agent")),
            "label": clean_text(doc.get("label")),
            "pid": pid,
            "cwd": clean_text(doc.get("cwd")),
            "session_key": doc.get("session_key"),
            "started_ts": doc.get("started_ts"),
            "started_epoch": started,
            "heartbeat_ts": doc.get("heartbeat_ts"),
            "heartbeat_epoch": beat,
            "heartbeat_interval_s": interval,
            "elapsed_s": elapsed,
            "heartbeat_age_s": round(beat_age, 1) if beat_age is not None else None,
            "state": "stale" if stale else "running",
        })
    entries.sort(key=lambda e: (e.get("started_epoch") or 0, e.get("run_id") or ""))
    return entries


def _status_line(entry):
    label = entry.get("label") or "-"
    elapsed = entry.get("elapsed_s")
    elapsed_s = "%ss" % elapsed if elapsed is not None else "?s"
    line = "%s %s label=%s elapsed=%s pid=%s" % (
        entry.get("state"), entry.get("agent"), label, elapsed_s, entry.get("pid"))
    if entry.get("cwd"):
        line += " cwd=%s" % entry["cwd"]
    return line


def cmd_status(args):
    entries = _load_running(args.running_dir)
    if args.json:
        print(json.dumps({"running": entries}, ensure_ascii=False, indent=2))
        return 0
    if not entries:
        print("no running delegations")
        return 0
    for entry in entries:
        print(_status_line(entry))
    return 0


def _run_key(entry):
    return entry.get("run_id") or "%s-%s" % (entry.get("agent"), entry.get("pid"))


def cmd_watch(args):
    interval = args.interval if args.interval and args.interval > 0 else 5.0
    seen = {}
    stale_announced = set()
    while True:
        entries = _load_running(args.running_dir)
        active = [e for e in entries if e["state"] == "running"]
        if args.json:
            print(json.dumps({"ts": _now_iso(), "running": entries}, ensure_ascii=False), flush=True)
        else:
            keys = {_run_key(e) for e in entries}
            for entry in entries:
                key = _run_key(entry)
                if entry["state"] == "stale":
                    if key not in stale_announced:
                        stale_announced.add(key)
                        print("stale record: %s (process not alive or heartbeat missing)" % _status_line(entry), flush=True)
                    continue
                print(_status_line(entry), flush=True)
                seen[key] = entry
            for key, entry in list(seen.items()):
                if key not in keys:
                    print("finished %s label=%s" % (entry.get("agent"), entry.get("label") or "-"), flush=True)
                    seen.pop(key, None)
        if not active:
            if not args.json:
                print("no running delegations", flush=True)
            return 0
        time.sleep(interval)


def cmd_running_start(args):
    now = time.time()
    doc = {
        "run_id": os.path.basename(args.file)[:-len(".json")] if args.file.endswith(".json") else os.path.basename(args.file),
        "pid": args.pid,
        "agent": args.agent,
        "label": args.label or None,
        "cwd": args.cwd,
        "session_key": args.session_key or None,
        "started_ts": _now_iso(),
        "started_epoch": args.started_epoch if args.started_epoch is not None else now,
        "heartbeat_ts": _now_iso(),
        "heartbeat_epoch": now,
        "heartbeat_interval_s": args.interval,
        "caller_session": args.caller_session or None,
        "state_dir": args.state_dir or None,
        "model": args.model or None,
        "effort": args.effort or None,
        "permission_mode": args.permission or None,
    }
    try:
        write_json_0600(args.file, doc)
    except OSError as exc:
        print("agent-run: cannot write running state %s: %s" % (args.file, exc), file=sys.stderr)
        return 1
    return 0


_CTRL_RE = re.compile(r"[\x00-\x1f\x7f]")


def clean_text(value):
    if not isinstance(value, str):
        return value
    return _CTRL_RE.sub(" ", value)


def _pid_alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True
    except OSError:
        return False


def cmd_running_beat(args):
    try:
        with open(args.file, encoding="utf-8") as f:
            doc = json.load(f)
    except Exception:
        return 0
    if not isinstance(doc, dict):
        return 0
    interval = args.interval if args.interval and args.interval > 0 else 5.0
    while True:
        time.sleep(interval)
        if args.parent_pid and not _pid_alive(args.parent_pid):
            try:
                os.unlink(args.file)
            except OSError:
                pass
            return 0
        now = time.time()
        doc["heartbeat_epoch"] = now
        doc["heartbeat_ts"] = _now_iso()
        agent = doc.get("agent") or ""
        label = doc.get("label")
        elapsed = max(0, int(now - float(doc.get("started_epoch") or now)))
        try:
            write_json_0600(args.file, doc)
        except OSError:
            return 1
        suffix = " (%s)" % label if label else ""
        print("agent-run: running %s%s %ds" % (agent, suffix, elapsed), file=sys.stderr, flush=True)


def _now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def cmd_auto(args):
    runs = load_runs(args.state_dir)
    agents = [a for a in args.agents if a]
    if not agents:
        print("no adapters available", file=sys.stderr)
        return 2
    candidates = []
    for agent in agents:
        balance = balance_for(args.balances_dir, agent)
        last = last_run_for(runs, agent)
        remaining = numeric(balance.get("remaining")) if balance.get("available") else None
        candidates.append({
            "agent": agent,
            "balance": balance,
            "remaining": remaining,
            "last_ts": last.get("ts") if last else None,
        })
    known_positive = [c for c in candidates if c["remaining"] is not None and c["remaining"] > 0]
    if known_positive:
        known_positive.sort(key=lambda c: (-c["remaining"], c["last_ts"] or "", c["agent"]))
        chosen = known_positive[0]
        reason = "%s has the highest known remaining balance (%s credits)" % (
            chosen["agent"], fmt_num(chosen["remaining"]))
    else:
        unknown = [c for c in candidates if c["remaining"] is None]
        if unknown:
            pool = unknown
            bucket = "no known remaining balance"
        else:
            pool = candidates
            bucket = "all known balances are exhausted"
        pool.sort(key=lambda c: (c["last_ts"] or "", c["agent"]))
        chosen = pool[0]
        if chosen["last_ts"]:
            reason = "%s; chose %s, least recently used (last run %s)" % (bucket, chosen["agent"], chosen["last_ts"])
        else:
            reason = "%s; chose %s, not used yet" % (bucket, chosen["agent"])
    print(chosen["agent"])
    print(reason)
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog="agent-state")
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status")
    p_status.add_argument("--running-dir", required=True)
    p_status.add_argument("--json", action="store_true")
    p_status.set_defaults(func=cmd_status)

    p_watch = sub.add_parser("watch")
    p_watch.add_argument("--running-dir", required=True)
    p_watch.add_argument("--interval", type=float, default=5.0)
    p_watch.add_argument("--json", action="store_true")
    p_watch.set_defaults(func=cmd_watch)

    p_credits = sub.add_parser("credits")
    p_credits.add_argument("--state-dir", required=True)
    p_credits.add_argument("--balances-dir", default="")
    p_credits.add_argument("--json", action="store_true")
    p_credits.add_argument("agents", nargs="+")
    p_credits.set_defaults(func=cmd_credits)

    p_auto = sub.add_parser("auto")
    p_auto.add_argument("--state-dir", required=True)
    p_auto.add_argument("--balances-dir", default="")
    p_auto.add_argument("agents", nargs="+")
    p_auto.set_defaults(func=cmd_auto)

    p_rstart = sub.add_parser("running-start")
    p_rstart.add_argument("--file", required=True)
    p_rstart.add_argument("--pid", type=int, required=True)
    p_rstart.add_argument("--agent", required=True)
    p_rstart.add_argument("--label", default="")
    p_rstart.add_argument("--cwd", default="")
    p_rstart.add_argument("--session-key", default="")
    p_rstart.add_argument("--model", default="")
    p_rstart.add_argument("--effort", default="")
    p_rstart.add_argument("--permission", default="")
    p_rstart.add_argument("--state-dir", default="")
    p_rstart.add_argument("--caller-session", default="")
    p_rstart.add_argument("--interval", type=float, default=5.0)
    p_rstart.add_argument("--started-epoch", type=float, default=None)
    p_rstart.set_defaults(func=cmd_running_start)

    p_rbeat = sub.add_parser("running-beat")
    p_rbeat.add_argument("--file", required=True)
    p_rbeat.add_argument("--interval", type=float, default=5.0)
    p_rbeat.add_argument("--parent-pid", type=int, default=0)
    p_rbeat.set_defaults(func=cmd_running_beat)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
