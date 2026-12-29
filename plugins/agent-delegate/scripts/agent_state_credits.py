# Credits and selection helpers for agent-state.py: balance/history reports and -a auto.
import json
import os
import statistics
import sys

from agent_state_running import numeric

NO_CREDIT_AGENTS = {"dsh", "doubao", "opencode"}

BALANCE_HINTS = {
    "qoder": "qoderclicn has no balance command; remaining Qoder Credits are shown in the Qoder CN app / qoder.cn usage page",
    "doubao": "doubao CLI has no quota command; the DoubaoWork desktop app (same account) shows remaining quota only in its UI",
    "workbuddy": "codebuddy CLI has no balance command; remaining credits are shown in the CodeBuddy/WorkBuddy app or account page (the result JSON reports per-run credits and per-model quota percent only)",
    "opencode": "opencode CLI has no balance command; remaining quota or credits are shown by the configured provider (OpenCode Zen console or the provider account page)",
}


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
    samples = stats["with_credits"]
    if remaining is not None:
        if p90 is not None and p90 > 0:
            out["remaining_runs_at_p90"] = int(remaining // p90)
            out["enough_for_p90"] = remaining >= p90
        elif samples and p90 == 0:
            out["remaining_runs_at_p90"] = "unlimited"
            out["enough_for_p90"] = True
        if median is not None and median > 0:
            out["remaining_runs_at_median"] = int(remaining // median)
        elif samples and median == 0:
            out["remaining_runs_at_median"] = "unlimited"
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
        if rep["agent"] in NO_CREDIT_AGENTS:
            print("  history: %d runs, 0 with reported credits (this agent's CLI does not report per-run credits)" % h["runs"])
        else:
            print("  history: %d runs, 0 with reported credits" % h["runs"])
    est = rep["estimate"]
    if est["samples"]:
        line = "  estimate: next run median %s, p90 %s (history)" % (fmt_num(est["median"]), fmt_num(est["p90"]))
        if est["remaining_runs_at_p90"] == "unlimited":
            line += "; remaining covers unlimited runs at p90"
        elif est["remaining_runs_at_p90"] is not None:
            line += "; remaining covers ~%d runs at p90" % est["remaining_runs_at_p90"]
        print(line)
    last = h.get("last_run")
    if last:
        print("  last run: %s label=%s ok=%s credits_run=%s duration_ms=%s" % (
            last.get("ts"), last.get("label"), last.get("ok"),
            fmt_num(last.get("credits_run")), fmt_num(last.get("duration_ms"))))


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
