"""Alert detection, evaluation and wake policy."""
from __future__ import annotations

import os
import time

from .constants import (EDIT_TOOLS, KIND_LABEL, KIND_PROPOSAL, PLUGIN_NAME,
                        SEARCH_TOOLS, SEVERITY, WAKE_KINDS)
from .store import (_active_subagents, delegate_path, emit_notification,
                    file_mtime, fmt_age, read_json, sanitize_text, state_dir)

def _tools_in_window(session: dict, ts: float, window: float):
    return [t for t in session.get("tools", []) if ts - float(t.get("ts") or 0) <= window]


def _subagent_activity(agent: dict) -> float:
    known = [float(agent.get("started_at") or 0), float(agent.get("last_event_at") or 0)]
    for key in ("transcript_path", "meta_path"):
        known.append(file_mtime(agent.get(key)))
    return max(known)


def _last_activity(session: dict) -> float:
    known = [float(session.get("last_event_at") or 0),
             file_mtime(session.get("transcript_path"))]
    for agent in _active_subagents(session).values():
        known.append(_subagent_activity(agent))
    return max(known)


def _edit_cycles(entries) -> int:
    cycles = 0
    for prev, cur in zip(entries, entries[1:]):
        old_p, new_p = prev.get("old"), prev.get("new")
        old_c, new_c = cur.get("old"), cur.get("new")
        if old_p is None and old_c is None:
            if new_c == new_p and new_c:
                cycles += 1
        elif old_c == new_p and new_c == old_p:
            cycles += 1
        elif old_c == old_p and new_c == new_p and new_p:
            cycles += 1
    for i in range(2, len(entries)):
        a, b, c = entries[i - 2], entries[i - 1], entries[i]
        if a.get("old") is None and b.get("old") is None and c.get("old") is None:
            if a.get("new") and c.get("new") == a.get("new") and b.get("new") != a.get("new"):
                cycles += 1
    return cycles


def _conditions(session: dict, ts: float, cfg: dict):
    """Return kind -> (active, evidence) for every detector."""
    out = {}
    phase = session.get("phase")
    window = float(cfg["loop_window_seconds"])
    restart = 1800.0

    if phase == "working" and not _active_subagents(session):
        pending = session.get("pending_tool") or {}
        if pending:
            start = max(float(pending.get("ts") or 0), file_mtime(session.get("transcript_path")))
            age = ts - start
            if age > cfg["tool_stall_seconds"]:
                out["stall"] = (True, "工具 %s 已运行 %s 无进展" % (
                    pending.get("name", "?"), fmt_age(age)) if cfg["lang"] == "zh" else
                    "tool %s running %s without progress" % (pending.get("name", "?"), fmt_age(age)))
        else:
            age = ts - _last_activity(session)
            if age > cfg["stall_seconds"]:
                out["stall"] = (True, "会话 %s 无活动（最后事件 %s）" % (
                    fmt_age(age), session.get("last_event", "?")) if cfg["lang"] == "zh" else
                    "no activity for %s (last event %s)" % (fmt_age(age), session.get("last_event", "?")))

    stalled_agents = []
    for aid, agent in _active_subagents(session).items():
        age = ts - _subagent_activity(agent)
        if age > cfg["subagent_stall_seconds"]:
            stalled_agents.append((agent.get("agent_type") or "subagent", aid, age))
    if stalled_agents:
        stalled_agents.sort(key=lambda x: -x[2])
        atype, aid, age = stalled_agents[0]
        out["subagent-stall"] = (True, "子代理 %s(%s) %s 无输出" % (atype, aid[-6:], fmt_age(age))
                                 if cfg["lang"] == "zh" else
                                 "subagent %s(%s) silent for %s" % (atype, aid[-6:], fmt_age(age)))

    recent = _tools_in_window(session, ts, window)

    by_file = {}
    for entry in recent:
        if entry.get("name") in EDIT_TOOLS and entry.get("file"):
            by_file.setdefault(entry["file"], []).append(entry)
    best_edit = None
    for path, entries in by_file.items():
        cycles = _edit_cycles(entries)
        if cycles >= cfg["edit_undo_cycles"]:
            if best_edit is None or cycles > best_edit[1]:
                best_edit = (path, cycles)
    if best_edit:
        path, cycles = best_edit
        out["edit-undo"] = (True, "%s 反复编辑 %d 次/%s" % (
            os.path.basename(path), cycles, fmt_age(window)) if cfg["lang"] == "zh" else
            "%s edited back and forth %dx in %s" % (os.path.basename(path), cycles, fmt_age(window)))

    searches = {}
    for entry in recent:
        if entry.get("name") in SEARCH_TOOLS:
            sig = entry.get("sig") or ""
            searches.setdefault(sig, [0, entry.get("pattern", "")])
            searches[sig][0] += 1
    best_search = None
    for sig, (count, pattern) in searches.items():
        if count >= cfg["grep_repeats"] and (best_search is None or count > best_search[0]):
            best_search = (count, pattern)
    if best_search:
        count, pattern = best_search
        out["grep-spiral"] = (True, "搜索 %r 重复 %d 次/%s" % (
            pattern[:40], count, fmt_age(window)) if cfg["lang"] == "zh" else
            "search %r repeated %dx in %s" % (pattern[:40], count, fmt_age(window)))

    denials = {}
    for entry in session.get("denials", []):
        if ts - float(entry.get("ts") or 0) <= window:
            denials.setdefault(entry.get("sig") or "", [0, entry.get("name", "?")])
            denials[entry.get("sig") or ""][0] += 1
    best_denial = None
    for sig, (count, name) in denials.items():
        if count >= cfg["permission_hammer"] and (best_denial is None or count > best_denial[0]):
            best_denial = (count, name)
    if best_denial:
        count, name = best_denial
        out["permission-hammer"] = (True, "%s 权限被拒 %d 次/%s" % (
            name, count, fmt_age(window)) if cfg["lang"] == "zh" else
            "%s denied %dx in %s" % (name, count, fmt_age(window)))

    if session.get("failure_streak", 0) >= cfg["error_cascade"]:
        streak = session["failure_streak"]
        out["error-cascade"] = (True, "连续 %d 次工具失败（最后 %s）" % (
            streak, session.get("last_tool", "?")) if cfg["lang"] == "zh" else
            "%d consecutive tool failures (last %s)" % (streak, session.get("last_tool", "?")))

    pct = session.get("context_used_pct")
    high_since = session.get("high_context_since")
    pre = float(session.get("last_precompact_at") or 0)
    post = float(session.get("last_postcompact_at") or 0)
    compaction_open = bool(pre and post < pre)
    compacting_window = compaction_open and ts - pre < cfg["compact_stall_seconds"]
    if (isinstance(pct, (int, float)) and pct >= cfg["context_threshold_pct"]
            and high_since is not None
            and ts - float(high_since) >= cfg["context_hold_seconds"]
            and post < float(high_since)):
        out["context-cliff"] = (True, "上下文 %.0f%% 持续 %s 未压缩" % (
            pct, fmt_age(ts - float(high_since))) if cfg["lang"] == "zh" else
            "context %.0f%% for %s without compaction" % (pct, fmt_age(ts - float(high_since))))
    pct_at = float(session.get("context_pct_at") or 0)
    critical = (isinstance(pct, (int, float)) and not isinstance(pct, bool)
                and not compaction_open and pct_at > 0 and post <= pct_at)
    if critical:
        streak = int(session.get("context_high_streak") or 0)
        critical = (pct >= cfg["context_critical_pct"]
                    or (pct >= cfg["context_pressure_pct"]
                        and streak >= cfg["context_pressure_probes"]))
    if critical:
        out["context-critical"] = (True, "上下文 %.0f%% 接近上限" % pct if cfg["lang"] == "zh"
                                   else "context %.0f%% near limit" % pct)
    if compacting_window:
        trigger = session.get("last_precompact_trigger") or ""
        pre_pct = session.get("precompact_context_pct")
        high_before = (isinstance(pre_pct, (int, float)) and not isinstance(pre_pct, bool)
                       and pre_pct >= cfg["context_threshold_pct"])
        if trigger == "auto" or high_before:
            elapsed = fmt_age(ts - pre)
            if cfg["lang"] == "zh":
                evidence = "压缩进行中（已 %s）" % elapsed
                if isinstance(pre_pct, (int, float)) and not isinstance(pre_pct, bool):
                    evidence += "，压缩前上下文 %.0f%%" % pre_pct
            else:
                evidence = "compaction in progress (%s)" % elapsed
                if isinstance(pre_pct, (int, float)) and not isinstance(pre_pct, bool):
                    evidence += ", context %.0f%% before" % pre_pct
            out["compacting"] = (True, evidence)
    if compaction_open and ts - pre >= cfg["compact_stall_seconds"]:
        out["compact-hang"] = (True, "PreCompact 后 %s 无 PostCompact" % fmt_age(ts - pre)
                               if cfg["lang"] == "zh" else
                               "no PostCompact %s after PreCompact" % fmt_age(ts - pre))

    server_errors = [e for e in session.get("stop_failures", [])
                     if e.get("kind") == "server" and ts - float(e.get("at") or 0) <= restart]
    if len(server_errors) >= 2:
        out["api-error"] = (True, "连续 %d 次 API 错误（%s）" % (
            len(server_errors), server_errors[-1].get("text", "")[:60]) if cfg["lang"] == "zh" else
            "%d consecutive API errors (%s)" % (
                len(server_errors), server_errors[-1].get("text", "")[:60]))

    sl_cfg = read_json(delegate_path(), None)
    if isinstance(sl_cfg, dict):
        hb = read_json(state_dir() / "heartbeat.json", {})
        last_probe = float((hb or {}).get("last_probe_at") or 0)
        if last_probe and ts - last_probe > cfg["self_heartbeat_seconds"]:
            out["watchdog-stale"] = (True, "探针已 %s 未更新" % fmt_age(ts - last_probe)
                                     if cfg["lang"] == "zh" else
                                     "probe silent for %s" % fmt_age(ts - last_probe))

    return out


def _notify_cooldown(kind: str, cfg: dict) -> float:
    if SEVERITY.get(kind, 1) >= 3:
        return float(cfg["notify_critical_cooldown_seconds"])
    return float(cfg["notify_cooldown_seconds"])


def evaluate(session: dict, ts: float, cfg: dict, channel: str = "probe"):
    """Update active alerts, emit due notifications. Returns (new, active)."""
    conditions = _conditions(session, ts, cfg)
    alerts = session.setdefault("alerts", {})
    memory = session.setdefault("notify_memory", {})
    new_alerts = []
    lang = cfg["lang"]
    for kind, (active, evidence) in conditions.items():
        if active:
            evidence = sanitize_text(evidence)
            entry = alerts.get(kind)
            if not entry:
                entry = {"since": ts, "last_notified_at": None, "count": 0}
                alerts[kind] = entry
            entry["evidence"] = evidence
            cooldown = _notify_cooldown(kind, cfg)
            if entry.get("last_notified_at") is None:
                last_note = float(memory.get(kind) or 0)
                rearm = min(float(cfg["notify_rearm_seconds"]), cooldown)
                due = last_note == 0 or ts - last_note >= rearm
            else:
                due = ts - float(entry["last_notified_at"]) >= cooldown
            if cfg["notify"] and due:
                proposal = KIND_PROPOSAL[lang][kind]
                emit_notification(session, kind, evidence, proposal, cfg, ts, channel)
                entry["last_notified_at"] = ts
                entry["count"] = int(entry.get("count") or 0) + 1
                memory[kind] = ts
                new_alerts.append({"kind": kind, "evidence": evidence, "proposal": proposal})
    for kind in list(alerts):
        if kind not in conditions or not conditions[kind][0]:
            del alerts[kind]
    if not alerts:
        session.pop("proposal", None)
    if new_alerts:
        new_alerts.sort(key=lambda a: (-SEVERITY.get(a["kind"], 1), a["kind"]))
        top = new_alerts[0]
        session["proposal"] = {"kind": top["kind"], "at": ts, "message": top["proposal"]}
    active = [{"kind": k, "evidence": v.get("evidence", ""),
               "since": v.get("since"), "count": v.get("count", 0)}
              for k, v in alerts.items()]
    active.sort(key=lambda a: (-SEVERITY.get(a["kind"], 1), -float(a.get("since") or 0)))
    return new_alerts, active


def _wake_reason(session: dict, alert: dict, cfg: dict) -> str:
    lang = cfg["lang"]
    prompt = sanitize_text((session.get("last_user_prompt") or "").strip().replace("\n", " "))
    if len(prompt) > 120:
        prompt = prompt[:120] + "…"
    label = KIND_LABEL[lang][alert["kind"]]
    proposal = KIND_PROPOSAL[lang][alert["kind"]]
    if lang == "zh":
        text = "[%s] 检测到%s：%s。%s。" % (
            PLUGIN_NAME, label, sanitize_text(alert["evidence"]), proposal)
        if prompt:
            text += " 原任务：%s" % prompt
    else:
        text = "[%s] %s: %s. %s." % (
            PLUGIN_NAME, label, sanitize_text(alert["evidence"]), proposal)
        if prompt:
            text += " Original task: %s" % prompt
    return text


def maybe_wake(session: dict, ts: float, cfg: dict, payload: dict):
    """Return a reason string when the Stop hook should block and continue."""
    if not cfg.get("wake") or not session.get("unattended"):
        return None
    alerts = session.get("alerts") or {}
    eligible = {k: v for k, v in alerts.items() if k in WAKE_KINDS}
    if not eligible:
        return None
    alerts = eligible
    ordered = sorted(alerts, key=lambda k: (-SEVERITY.get(k, 1), float(alerts[k].get("since") or 0)))
    top_kind = ordered[0]
    wake = session.setdefault("wake", {"times": []})
    times = [float(t) for t in wake.get("times", []) if ts - float(t) <= 7 * 86400]
    episode_start = float(alerts[top_kind].get("since") or ts)
    episode = [t for t in times if t >= episode_start]
    if len(episode) >= cfg["wake_max_per_round"]:
        return None
    day = time.strftime("%Y-%m-%d", time.localtime(ts))
    if sum(1 for t in times if time.strftime("%Y-%m-%d", time.localtime(t)) == day) >= cfg["wake_max_per_day"]:
        return None
    window = float(cfg["wake_window_seconds"])
    if sum(1 for t in times if ts - t <= window) >= cfg["wake_max_per_window"]:
        return None
    if times:
        gap = min(cfg["wake_backoff_max_seconds"],
                  cfg["wake_backoff_base_seconds"] * (2 ** max(0, len(episode) - 1)))
        if ts - max(times) < gap:
            return None
    if payload.get("stop_hook_active") and times and ts - max(times) < 60:
        return None
    times.append(ts)
    wake["times"] = times[-50:]
    wake["last_at"] = ts
    alert = {"kind": top_kind, "evidence": alerts[top_kind].get("evidence", "")}
    return _wake_reason(session, alert, cfg)
