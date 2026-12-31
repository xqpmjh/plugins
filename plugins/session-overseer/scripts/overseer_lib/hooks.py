"""Hook event application and the hook command entry point."""
from __future__ import annotations

import os
import re
from pathlib import Path

from .constants import AGENT_ID_RE, EDIT_TOOLS, PLUGIN_NAME, SEARCH_TOOLS
from .detect import evaluate, maybe_wake
from .notify import kind_label, terminal_sequence
from .store import (_active_subagents, _new_session, _stop_active_subagents,
                    digest, load_config, load_session, now_ts, prune_by_age,
                    read_json, safe_id, sanitize_text, save_session, state_lock,
                    valid_transcript_path)

def _tool_entry(payload: dict, ts: float, ok: bool) -> dict:
    name = payload.get("tool_name") or "?"
    tool_input = payload.get("tool_input") if isinstance(payload.get("tool_input"), dict) else {}
    entry = {"name": name, "ts": ts, "ok": ok, "sig": name + ":" + digest(tool_input)}
    if name in EDIT_TOOLS:
        path = tool_input.get("file_path") or tool_input.get("path") or tool_input.get("notebook_path")
        if path:
            entry["file"] = str(path)
        if name == "Edit":
            entry["old"] = digest(str(tool_input.get("old_string", "")))
            entry["new"] = digest(str(tool_input.get("new_string", "")))
        elif name == "MultiEdit":
            edits = tool_input.get("edits") if isinstance(tool_input.get("edits"), list) else []
            entry["old"] = digest([str(e.get("old_string", "")) for e in edits if isinstance(e, dict)])
            entry["new"] = digest([str(e.get("new_string", "")) for e in edits if isinstance(e, dict)])
        elif name == "Write":
            entry["new"] = digest(str(tool_input.get("content", "")))
    elif name in SEARCH_TOOLS:
        pattern = str(tool_input.get("pattern") or "")
        path = str(tool_input.get("path") or "")
        entry["pattern"] = pattern
        entry["sig"] = "%s:%s:%s" % (name, pattern.strip().lower(), path)
    return entry


def _error_text(payload: dict) -> str:
    parts = []
    for key in ("error", "error_type", "errorType", "error_details", "reason", "stop_reason",
                "message", "matcher"):
        value = payload.get(key)
        if value:
            parts.append(str(value))
    return " ".join(parts).strip()


def _is_quota_error(text: str) -> bool:
    low = text.lower()
    return any(token in low for token in ("rate_limit", "rate limit", "ratelimit", "429",
                                          "usage limit", "quota", "resets at", "resets_at"))


def _derive_subagent_transcript(session: dict, payload: dict, agent_id: str) -> str:
    given = payload.get("transcript_path") or ""
    norm = given.replace("\\", "/")
    if "/subagents/agent-" in norm and valid_transcript_path(given):
        return given
    main = session.get("transcript_path") or given
    if not agent_id or not valid_transcript_path(main):
        return ""
    parent = Path(main).parent
    sid = safe_id(session.get("session_id") or "")
    stem = agent_id if agent_id.startswith("agent-") else "agent-" + agent_id
    return str(parent / sid / "subagents" / (stem + ".jsonl"))


def _set_state(session: dict, phase: str, classification: str = "") -> None:
    # Every phase/classification write goes through here; working always clears classification.
    session["phase"] = phase
    session["classification"] = classification


def _apply_event(session: dict, payload: dict, event: str, ts: float, cfg: dict) -> None:
    session["updated_at"] = ts
    session["last_event"] = event
    session["last_event_at"] = ts
    transcript_value = payload.get("transcript_path")
    if transcript_value and valid_transcript_path(transcript_value):
        session["transcript_path"] = transcript_value
    for key in ("cwd",):
        if payload.get(key) and not session.get(key):
            session[key] = payload[key]

    if event == "SessionStart":
        if payload.get("source") == "clear":
            session["tools"] = []
            session["denials"] = []
            session["alerts"] = {}
            session["stop_failures"] = []
            session["subagents"] = {}
            session["high_context_since"] = None
            session["context_high_streak"] = 0
            session["context_pct_at"] = 0
            session["last_precompact_at"] = 0
            session["last_postcompact_at"] = 0
            session["last_precompact_trigger"] = ""
            session["precompact_context_pct"] = None
        _stop_active_subagents(session, ts)
        _set_state(session, "idle", "DONE")
        env_flag = os.environ.get("OVERSEER_UNATTENDED")
        if env_flag is not None:
            session["unattended"] = env_flag.strip().lower() not in ("0", "false", "no", "off", "")
        session.setdefault("started_at", ts)
    elif event == "UserPromptSubmit":
        _stop_active_subagents(session, ts)
        if float(session.get("last_precompact_at") or 0) > float(session.get("last_postcompact_at") or 0):
            session["last_precompact_at"] = 0
            session["last_precompact_trigger"] = ""
            session["precompact_context_pct"] = None
        _set_state(session, "working")
        prompt = payload.get("prompt")
        if not isinstance(prompt, str):
            prompt = payload.get("user_prompt") if isinstance(payload.get("user_prompt"), str) else ""
        session["last_user_prompt"] = prompt[:300]
        session["last_user_prompt_at"] = ts
        session["failure_streak"] = 0
        session["stop_failures"] = []
        session.pop("quota", None)
    elif event == "PreToolUse":
        name = payload.get("tool_name") or "?"
        _set_state(session, "working")
        session["pending_tool"] = {"name": name, "ts": ts,
                                   "sig": name + ":" + digest(payload.get("tool_input") or {})}
    elif event == "PostToolUse":
        _set_state(session, "working")
        session["pending_tool"] = None
        session["failure_streak"] = 0
        session["stop_failures"] = []
        session["last_tool"] = payload.get("tool_name") or "?"
        session["last_tool_at"] = ts
        session["tools"] = prune_by_age(
            session.get("tools", []) + [_tool_entry(payload, ts, True)], "ts", ts - 3600, 80)
    elif event == "PostToolUseFailure":
        name = payload.get("tool_name") or "?"
        _set_state(session, "working")
        session["pending_tool"] = None
        session["failure_streak"] = int(session.get("failure_streak") or 0) + 1
        session["last_failure_at"] = ts
        session["last_tool"] = name
        session["last_tool_at"] = ts
        session["tools"] = prune_by_age(
            session.get("tools", []) + [_tool_entry(payload, ts, False)], "ts", ts - 3600, 80)
        text = _error_text(payload).lower()
        if any(token in text for token in ("permission", "denied", "not allowed", "requires approval")):
            sig = name + ":" + digest(payload.get("tool_input") or {})
            session["denials"] = prune_by_age(
                session.get("denials", []) + [{"sig": sig, "name": name, "ts": ts}],
                "ts", ts - 3600, 80)
    elif event == "PermissionDenied":
        name = payload.get("tool_name") or "?"
        sig = name + ":" + digest(payload.get("tool_input") or {})
        session["denials"] = prune_by_age(
            session.get("denials", []) + [{"sig": sig, "name": name, "ts": ts}],
            "ts", ts - 3600, 80)
    elif event == "Notification":
        kind = ""
        for key in ("notification_type", "notificationType", "type", "matcher"):
            value = payload.get(key)
            if isinstance(value, str) and value:
                kind = value
                break
        if kind in ("idle_prompt", "agent_needs_input", "permission_prompt"):
            _set_state(session, "waiting-user", "WAITING-ON-USER")
        elif kind == "agent_completed":
            _set_state(session, "idle", "DONE")
        elif kind == "quota_auto_resume_stale":
            _set_state(session, "waiting-quota", "WAITING-ON-QUOTA")
    elif event == "Stop":
        session["pending_tool"] = None
        recent_err = any(ts - float(e.get("at") or 0) <= 300
                         for e in session.get("stop_failures", []))
        if recent_err:
            _set_state(session, "idle", "ERROR")
        elif session.get("failure_streak", 0) > 0 or _active_subagents(session):
            _set_state(session, "idle", "STOPPED-MID-TASK")
        else:
            _set_state(session, "idle", "DONE")
    elif event == "SubagentStart":
        agent_id = str(payload.get("agent_id") or payload.get("agentId") or "")
        if not AGENT_ID_RE.match(agent_id):
            agent_id = ""
        if agent_id:
            transcript = _derive_subagent_transcript(session, payload, agent_id)
            meta = transcript[:-6] + ".meta.json" if transcript.endswith(".jsonl") else ""
            meta_data = read_json(Path(meta), {}) if meta else {}
            session.setdefault("subagents", {})[agent_id] = {
                "agent_type": payload.get("agent_type") or (meta_data or {}).get("agentType") or "subagent",
                "description": (meta_data or {}).get("description", ""),
                "transcript_path": transcript,
                "meta_path": meta,
                "started_at": ts,
                "last_event_at": ts,
                "stopped_at": None,
            }
            _set_state(session, "working")
    elif event == "SubagentStop":
        agent_id = str(payload.get("agent_id") or payload.get("agentId") or "")
        agents = session.setdefault("subagents", {})
        if AGENT_ID_RE.match(agent_id) and agent_id in agents:
            agents[agent_id]["stopped_at"] = ts
            agents[agent_id]["last_event_at"] = ts
        if (session.get("phase") == "idle"
                and session.get("classification") == "STOPPED-MID-TASK"
                and not _active_subagents(session)
                and int(session.get("failure_streak") or 0) == 0):
            _set_state(session, "idle", "DONE")
    elif event == "PreCompact":
        session["last_precompact_at"] = ts
        trigger = payload.get("trigger")
        session["last_precompact_trigger"] = (
            sanitize_text(trigger)[:20] if isinstance(trigger, str) else "")
        pct = session.get("context_used_pct")
        pct_at = float(session.get("context_pct_at") or 0)
        session["precompact_context_pct"] = (
            pct if pct_at and isinstance(pct, (int, float)) and not isinstance(pct, bool) else None)
    elif event == "PostCompact":
        session["last_postcompact_at"] = ts
        session["high_context_since"] = None
        session["context_high_streak"] = 0
        session["context_pct_at"] = 0
    elif event == "StopFailure":
        text = _error_text(payload)
        if _is_quota_error(text):
            resets = ""
            match = re.search(r"resets?[_ ]at[^,;\n]*", text, re.I)
            if match:
                resets = match.group(0)[:80]
            session["quota"] = {"at": ts, "resets": resets, "text": text[:120]}
            _set_state(session, "waiting-quota", "WAITING-ON-QUOTA")
            session["stop_failures"] = []
        else:
            _set_state(session, "idle", "ERROR")
            session["stop_failures"] = prune_by_age(
                session.get("stop_failures", []) + [{"at": ts, "kind": "server", "text": text[:120]}],
                "at", ts - 1800, 20)
    elif event == "SessionEnd":
        _set_state(session, "ended", session.get("classification") or "")
        session["pending_tool"] = None
        session["ended_at"] = ts
        if float(session.get("last_precompact_at") or 0) > float(session.get("last_postcompact_at") or 0):
            session["last_precompact_at"] = 0
            session["last_precompact_trigger"] = ""
            session["precompact_context_pct"] = None
        _stop_active_subagents(session, ts)


def handle_hook(payload: dict) -> dict:
    event = payload.get("hook_event_name") if isinstance(payload, dict) else None
    session_id = str(payload.get("session_id") or "") if isinstance(payload, dict) else ""
    if not event or not session_id:
        return {}
    cfg = load_config()
    ts = now_ts()
    with state_lock():
        session = load_session(session_id) or _new_session(session_id, ts)
        _apply_event(session, payload, event, ts, cfg)
        for agent_id, agent in list((session.get("subagents") or {}).items()):
            if agent.get("stopped_at") and ts - float(agent["stopped_at"]) > 86400:
                del session["subagents"][agent_id]
        new_alerts, active = evaluate(session, ts, cfg, channel="hook")
        wake_reason = maybe_wake(session, ts, cfg, payload) if event == "Stop" else None
        save_session(session)

    if wake_reason:
        return {"decision": "block", "reason": wake_reason,
                "systemMessage": "[%s] auto-wake: %s" % (PLUGIN_NAME, wake_reason[:300])}
    if new_alerts:
        lang = cfg["lang"]
        summaries = []
        sequences = []
        for alert in new_alerts:
            title = kind_label(alert["kind"], lang)
            summaries.append("[%s] %s: %s — %s" % (
                PLUGIN_NAME, title, alert["evidence"], alert["proposal"]))
            sequences.append(terminal_sequence(alert["kind"], alert["evidence"], cfg))
        result = {"systemMessage": " | ".join(summaries)}
        sequence = "".join(sequences)
        if sequence:
            result["terminalSequence"] = sequence
        return result
    return {}
