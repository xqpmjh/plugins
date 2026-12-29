#!/usr/bin/env python3
"""Session overseer (监军): detect stuck, looping or abnormal Claude Code sessions.

One stdlib-only script with several entry points:
  hook                 read one hook event JSON on stdin and record it
  statusline           statusLine command: probe, delegate, append one line
  check                evaluate every known session once (external timer)
  install-statusline   wrap the configured statusLine command with this one
  status|unattended|config  operator commands used by the plugin skill

State lives under ${OVERSEER_STATE_DIR:-${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer}.
Nothing here blocks a tool call; only an unattended session on a Stop event may
answer with a block decision, and only when wake is enabled and within limits.
"""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PLUGIN_NAME = "session-overseer"
CONTROL_CHARS = re.compile(r"[\x00-\x1f\x7f-\x9f]")
AGENT_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
RUNTIME_REL = ("statusline", "session-overseer")
STATE_VERSION = 1
PHASES = ("working", "idle", "waiting-user", "waiting-quota", "ended")
CLASSIFICATIONS = ("DONE", "WAITING-ON-USER", "WAITING-ON-QUOTA", "STOPPED-MID-TASK", "ERROR")

DEFAULTS = {
    "lang": "en",
    "stall_seconds": 900,
    "tool_stall_seconds": 1800,
    "subagent_stall_seconds": 900,
    "loop_window_seconds": 600,
    "edit_undo_cycles": 3,
    "grep_repeats": 4,
    "permission_hammer": 3,
    "error_cascade": 4,
    "context_threshold_pct": 85.0,
    "context_hold_seconds": 300,
    "compact_stall_seconds": 600,
    "notify_cooldown_seconds": 1800,
    "notify": True,
    "wake": False,
    "wake_window_seconds": 10800,
    "wake_max_per_window": 1,
    "wake_max_per_day": 2,
    "wake_max_per_round": 5,
    "wake_backoff_base_seconds": 120,
    "wake_backoff_max_seconds": 1800,
    "self_heartbeat_seconds": 18000,
    "statusline_line": True,
    "statusline_refresh_seconds": 10,
}

BOOL_KEYS = {"notify", "wake", "statusline_line"}

KIND_LABEL = {
    "zh": {
        "stall": "会话卡住",
        "subagent-stall": "子代理卡住",
        "edit-undo": "编辑反复",
        "grep-spiral": "搜索循环",
        "permission-hammer": "权限重试",
        "error-cascade": "连续报错",
        "context-cliff": "上下文未压缩",
        "compact-hang": "压缩挂起",
        "api-error": "API 连续错误",
        "watchdog-stale": "探针停更",
    },
    "en": {
        "stall": "stalled",
        "subagent-stall": "subagent stalled",
        "edit-undo": "edit-undo loop",
        "grep-spiral": "grep spiral",
        "permission-hammer": "permission hammer",
        "error-cascade": "error cascade",
        "context-cliff": "context cliff",
        "compact-hang": "compact hang",
        "api-error": "api errors",
        "watchdog-stale": "probe stale",
    },
}

KIND_PROPOSAL = {
    "zh": {
        "stall": "检查终端是否还在等 API；确认后可发送：继续，请先汇报当前进度与阻塞点",
        "subagent-stall": "查看或终止该子代理，让主代理接手它的未完成步骤",
        "edit-undo": "建议发送：停止反复修改，说明每次改动的原因并换一种做法",
        "grep-spiral": "建议发送：停止重复搜索，先总结已知信息再继续",
        "permission-hammer": "建议发送：停止重复请求权限，说明需要的权限与原因",
        "error-cascade": "建议发送：先阅读报错并汇总根因，不要再重试同一操作",
        "context-cliff": "建议 /compact，或新开会话并带上进度摘要",
        "compact-hang": "建议按 Esc 中断后重试 /compact，或新开会话",
        "api-error": "检查网络/代理后重试；若为用量限额则等待重置时间",
        "watchdog-stale": "检查状态栏探针是否还在运行，或手动运行 check",
    },
    "en": {
        "stall": "Check whether the terminal is waiting on an API call; then send: continue and report progress and blockers",
        "subagent-stall": "Inspect or stop the subagent and let the main agent take over its unfinished step",
        "edit-undo": "Send: stop repeating the same edits, explain why, and change approach",
        "grep-spiral": "Send: stop repeating searches, summarize what is known, then continue",
        "permission-hammer": "Send: stop requesting the same permission; explain which permission and why",
        "error-cascade": "Send: read the errors, summarize the root cause, and stop retrying the same action",
        "context-cliff": "Run /compact, or start a new session with a progress summary",
        "compact-hang": "Press Esc, retry /compact, or start a new session",
        "api-error": "Check network/proxy and retry; if it is a usage limit, wait for the reset time",
        "watchdog-stale": "Check whether the statusline probe is running, or run check manually",
    },
}

PHASE_LABEL = {
    "zh": {
        "working": "工作中",
        "idle": "空闲",
        "waiting-user": "等待输入",
        "waiting-quota": "等待额度",
        "ended": "已结束",
    },
    "en": {
        "working": "working",
        "idle": "idle",
        "waiting-user": "waiting input",
        "waiting-quota": "waiting quota",
        "ended": "ended",
    },
}

SEVERITY = {
    "stall": 3, "subagent-stall": 3, "compact-hang": 3, "api-error": 3,
    "context-cliff": 2, "error-cascade": 2, "edit-undo": 2,
    "grep-spiral": 2, "permission-hammer": 2, "watchdog-stale": 2,
}

EDIT_TOOLS = {"Edit", "MultiEdit", "Write", "NotebookEdit"}
SEARCH_TOOLS = {"Grep", "Glob"}
WAKE_KINDS = {"subagent-stall", "compact-hang", "api-error", "error-cascade"}


# ---------------------------------------------------------------- paths/config

def now_ts() -> float:
    override = os.environ.get("OVERSEER_NOW") if os.environ.get("OVERSEER_TESTING") == "1" else None
    if override:
        try:
            return float(override)
        except ValueError:
            pass
    return time.time()


def config_dir() -> Path:
    raw = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(raw).expanduser() if raw else Path.home() / ".claude"


def state_dir() -> Path:
    raw = os.environ.get("OVERSEER_STATE_DIR")
    return Path(raw).expanduser() if raw else config_dir() / PLUGIN_NAME


def install_dir() -> Path:
    """Installation metadata shared with repo deploy scripts; never overridden by OVERSEER_STATE_DIR."""
    return config_dir() / PLUGIN_NAME


def delegate_path() -> Path:
    return install_dir() / "statusline.json"


def read_json(path: Path, default=None):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def write_json(path: Path, data) -> None:
    _ensure_private_dir(path.parent)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".tmp-", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False, sort_keys=True, indent=1)
            fh.write("\n")
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _coerce(key: str, value):
    default = DEFAULTS[key]
    if key in BOOL_KEYS:
        if isinstance(value, bool):
            return value
        text = str(value).strip().lower()
        return text not in ("0", "false", "no", "off", "")
    if isinstance(default, int):
        return int(float(value))
    if isinstance(default, float):
        return float(value)
    return str(value)


def load_config() -> dict:
    cfg = dict(DEFAULTS)
    stored = read_json(state_dir() / "config.json", {})
    if isinstance(stored, dict):
        for key, value in stored.items():
            if key in DEFAULTS:
                try:
                    cfg[key] = _coerce(key, value)
                except (ValueError, TypeError):
                    pass
    for key in DEFAULTS:
        env = os.environ.get("OVERSEER_" + key.upper())
        if env is not None:
            try:
                cfg[key] = _coerce(key, env)
            except (ValueError, TypeError):
                pass
    if cfg["lang"] not in ("zh", "en"):
        cfg["lang"] = "en"
    return cfg


@contextlib.contextmanager
def state_lock():
    lock_path = state_dir() / ".lock"
    try:
        _ensure_private_dir(lock_path.parent)
        flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
        fh = os.fdopen(os.open(str(lock_path), flags, 0o600), "a+")
    except OSError:
        yield
        return
    mode = None
    try:
        try:
            import fcntl
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
            mode = "fcntl"
        except ImportError:
            try:
                import msvcrt
                if not fh.read(1):
                    fh.write("0")
                    fh.flush()
                fh.seek(0)
                msvcrt.locking(fh.fileno(), msvcrt.LK_LOCK, 1)
                mode = "msvcrt"
            except (ImportError, OSError):
                mode = None
        except OSError:
            mode = None
        yield
    finally:
        try:
            if mode == "fcntl":
                import fcntl
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
            elif mode == "msvcrt":
                import msvcrt
                fh.seek(0)
                msvcrt.locking(fh.fileno(), msvcrt.LK_UNLCK, 1)
        except (ImportError, OSError):
            pass
        try:
            fh.close()
        except OSError:
            pass


def safe_id(raw: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9_.-]", "_", str(raw or ""))[:128].strip(".")
    if not cleaned:
        cleaned = "unknown-" + hashlib.sha1(str(raw).encode("utf-8")).hexdigest()[:8]
    return cleaned


def sanitize_text(value, limit=None) -> str:
    text = CONTROL_CHARS.sub("", str(value))
    return text[:limit] if limit is not None else text


def _ensure_private_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(path, 0o700)
    except OSError:
        pass


def valid_transcript_path(raw: str) -> bool:
    if not isinstance(raw, str) or not raw or CONTROL_CHARS.search(raw):
        return False
    try:
        root = (config_dir() / "projects").resolve()
        path = Path(raw).expanduser().resolve()
        path.relative_to(root)
    except (OSError, ValueError):
        return False
    return path.suffix == ".jsonl"


def session_path(session_id: str) -> Path:
    return state_dir() / "sessions" / (safe_id(session_id) + ".json")


def _new_session(session_id: str, ts: float) -> dict:
    return {
        "schema_version": STATE_VERSION,
        "session_id": session_id,
        "started_at": ts,
        "updated_at": ts,
        "phase": "idle",
        "classification": "DONE",
        "tools": [],
        "denials": [],
        "stop_failures": [],
        "alerts": {},
        "notify_memory": {},
        "wake": {"times": []},
        "subagents": {},
        "unattended": False,
        "failure_streak": 0,
    }


def _normalize_session(data: dict, session_id: str, ts: float) -> dict:
    base = _new_session(session_id, ts)
    version = data.get("schema_version")
    if isinstance(version, int) and version > STATE_VERSION:
        return {}
    merged = dict(data)
    for key, value in base.items():
        if key not in merged:
            merged[key] = value
    merged["schema_version"] = STATE_VERSION
    if merged.get("phase") not in PHASES:
        merged["phase"] = "idle"
    if merged.get("classification") != "" and merged.get("classification") not in CLASSIFICATIONS:
        merged["classification"] = "DONE"
    if (merged.get("phase") == "working" and merged.get("last_event") == "SubagentStop"
            and merged.get("classification")):
        cls = merged["classification"]
        if cls == "WAITING-ON-USER":
            merged["phase"] = "waiting-user"
        elif cls == "WAITING-ON-QUOTA":
            merged["phase"] = "waiting-quota"
        else:
            merged["phase"] = "idle"
    return merged


def load_session(session_id: str) -> dict:
    data = read_json(session_path(session_id), None)
    if not isinstance(data, dict):
        return {}
    return _normalize_session(data, session_id, now_ts())


def save_session(session: dict) -> None:
    session["schema_version"] = STATE_VERSION
    write_json(session_path(str(session.get("session_id"))), session)


def digest(obj) -> str:
    try:
        text = json.dumps(obj, ensure_ascii=False, sort_keys=True)
    except (TypeError, ValueError):
        text = repr(obj)
    return hashlib.sha1(text.encode("utf-8", "replace")).hexdigest()[:12]


def file_mtime(path) -> float:
    if not path:
        return 0.0
    try:
        return os.path.getmtime(path)
    except OSError:
        return 0.0


def fmt_age(seconds: float) -> str:
    seconds = max(0.0, float(seconds))
    if seconds < 60:
        return "%ds" % int(seconds)
    if seconds < 3600:
        return "%dm" % int(seconds // 60)
    return "%.1fh" % (seconds / 3600.0)


def prune_by_age(items, ts_key: str, cutoff: float, limit: int = 80):
    kept = [x for x in items if isinstance(x, dict) and float(x.get(ts_key) or 0) >= cutoff]
    return kept[-limit:]


# ---------------------------------------------------------------- notifications

def _desktop_notify(title: str, body: str) -> None:
    try:
        if sys.platform == "darwin":
            script = "display notification %s with title %s" % (
                json.dumps(body), json.dumps(title))
            subprocess.run(["osascript", "-e", script], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=5)
        elif shutil.which("notify-send"):
            subprocess.run(["notify-send", title, body], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=5)
    except (OSError, subprocess.SubprocessError):
        pass


def emit_notification(session: dict, kind: str, evidence: str, proposal: str,
                      cfg: dict, ts: float) -> None:
    lang = cfg["lang"]
    title = "监军: %s" % KIND_LABEL[lang][kind] if lang == "zh" else "overseer: %s" % KIND_LABEL[lang][kind]
    body = "%s — %s" % (sanitize_text(evidence), proposal)
    log_path = os.environ.get("OVERSEER_NOTIFY_LOG") if os.environ.get("OVERSEER_TESTING") == "1" else None
    if log_path:
        try:
            flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)
            with os.fdopen(os.open(log_path, flags, 0o600), "a", encoding="utf-8") as fh:
                fh.write(json.dumps({
                    "at": ts, "kind": kind, "session_id": sanitize_text(session.get("session_id") or ""),
                    "title": title, "body": body, "evidence": sanitize_text(evidence),
                }, ensure_ascii=False) + "\n")
        except OSError:
            pass
    if not cfg.get("notify") or os.environ.get("OVERSEER_NOTIFY_DISABLE"):
        return
    _desktop_notify(title, body)


def terminal_sequence(kind: str, evidence: str, cfg: dict) -> str:
    lang = cfg["lang"]
    title = KIND_LABEL[lang][kind]
    body = sanitize_text(evidence).replace(";", ",")
    return "\x1b]777;notify;session-overseer: %s;%s\x07" % (title, body)


# ---------------------------------------------------------------- detection

def _tools_in_window(session: dict, ts: float, window: float):
    return [t for t in session.get("tools", []) if ts - float(t.get("ts") or 0) <= window]


def _active_subagents(session: dict) -> dict:
    return {aid: a for aid, a in (session.get("subagents") or {}).items()
            if not a.get("stopped_at")}


def _stop_active_subagents(session: dict, ts: float) -> None:
    for agent in (session.get("subagents") or {}).values():
        if not agent.get("stopped_at"):
            agent["stopped_at"] = ts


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
    if (isinstance(pct, (int, float)) and pct >= cfg["context_threshold_pct"]
            and high_since is not None
            and ts - float(high_since) >= cfg["context_hold_seconds"]
            and float(session.get("last_postcompact_at") or 0) < float(high_since)):
        out["context-cliff"] = (True, "上下文 %.0f%% 持续 %s 未压缩" % (
            pct, fmt_age(ts - float(high_since))) if cfg["lang"] == "zh" else
            "context %.0f%% for %s without compaction" % (pct, fmt_age(ts - float(high_since))))

    pre = float(session.get("last_precompact_at") or 0)
    post = float(session.get("last_postcompact_at") or 0)
    if pre and post < pre and ts - pre >= cfg["compact_stall_seconds"]:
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


def evaluate(session: dict, ts: float, cfg: dict):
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
            last_note = max(float(entry.get("last_notified_at") or 0),
                            float(memory.get(kind) or 0))
            due = last_note == 0 or ts - last_note >= cfg["notify_cooldown_seconds"]
            if cfg["notify"] and due:
                proposal = KIND_PROPOSAL[lang][kind]
                emit_notification(session, kind, evidence, proposal, cfg, ts)
                entry["last_notified_at"] = ts
                entry["count"] = int(entry.get("count") or 0) + 1
                memory[kind] = ts
                session["proposal"] = {"kind": kind, "at": ts, "message": proposal}
                new_alerts.append({"kind": kind, "evidence": evidence, "proposal": proposal})
    for kind in list(alerts):
        if kind not in conditions or not conditions[kind][0]:
            del alerts[kind]
    if not alerts:
        session.pop("proposal", None)
    active = [{"kind": k, "evidence": v.get("evidence", ""),
               "since": v.get("since"), "count": v.get("count", 0)}
              for k, v in alerts.items()]
    active.sort(key=lambda a: (-SEVERITY.get(a["kind"], 1), -float(a.get("since") or 0)))
    return new_alerts, active


# ---------------------------------------------------------------- waking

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


# ---------------------------------------------------------------- hook entry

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
            session["last_precompact_at"] = 0
            session["last_postcompact_at"] = 0
        _stop_active_subagents(session, ts)
        session["phase"] = "idle"
        session["classification"] = "DONE"
        env_flag = os.environ.get("OVERSEER_UNATTENDED")
        if env_flag is not None:
            session["unattended"] = env_flag.strip().lower() not in ("0", "false", "no", "off", "")
        session.setdefault("started_at", ts)
    elif event == "UserPromptSubmit":
        _stop_active_subagents(session, ts)
        if float(session.get("last_precompact_at") or 0) > float(session.get("last_postcompact_at") or 0):
            session["last_precompact_at"] = 0
        session["phase"] = "working"
        session["classification"] = ""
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
        session["phase"] = "working"
        session["pending_tool"] = {"name": name, "ts": ts,
                                   "sig": name + ":" + digest(payload.get("tool_input") or {})}
    elif event == "PostToolUse":
        session["phase"] = "working"
        session["pending_tool"] = None
        session["failure_streak"] = 0
        session["stop_failures"] = []
        session["last_tool"] = payload.get("tool_name") or "?"
        session["last_tool_at"] = ts
        session["tools"] = prune_by_age(
            session.get("tools", []) + [_tool_entry(payload, ts, True)], "ts", ts - 3600, 80)
    elif event == "PostToolUseFailure":
        name = payload.get("tool_name") or "?"
        session["phase"] = "working"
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
            session["phase"] = "waiting-user"
            session["classification"] = "WAITING-ON-USER"
        elif kind == "agent_completed":
            session["phase"] = "idle"
            session["classification"] = "DONE"
        elif kind == "quota_auto_resume_stale":
            session["phase"] = "waiting-quota"
            session["classification"] = "WAITING-ON-QUOTA"
    elif event == "Stop":
        session["phase"] = "idle"
        session["pending_tool"] = None
        recent_err = any(ts - float(e.get("at") or 0) <= 300
                         for e in session.get("stop_failures", []))
        if recent_err:
            session["classification"] = "ERROR"
        elif session.get("failure_streak", 0) > 0 or _active_subagents(session):
            session["classification"] = "STOPPED-MID-TASK"
        else:
            session["classification"] = "DONE"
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
            session["phase"] = "working"
    elif event == "SubagentStop":
        agent_id = str(payload.get("agent_id") or payload.get("agentId") or "")
        agents = session.setdefault("subagents", {})
        if AGENT_ID_RE.match(agent_id) and agent_id in agents:
            agents[agent_id]["stopped_at"] = ts
            agents[agent_id]["last_event_at"] = ts
    elif event == "PreCompact":
        session["last_precompact_at"] = ts
        session["phase"] = "working"
    elif event == "PostCompact":
        session["last_postcompact_at"] = ts
        session["high_context_since"] = None
        session["phase"] = "working"
    elif event == "StopFailure":
        text = _error_text(payload)
        if _is_quota_error(text):
            resets = ""
            match = re.search(r"resets?[_ ]at[^,;\n]*", text, re.I)
            if match:
                resets = match.group(0)[:80]
            session["quota"] = {"at": ts, "resets": resets, "text": text[:120]}
            session["phase"] = "waiting-quota"
            session["classification"] = "WAITING-ON-QUOTA"
            session["stop_failures"] = []
        else:
            session["phase"] = "idle"
            session["classification"] = "ERROR"
            session["stop_failures"] = prune_by_age(
                session.get("stop_failures", []) + [{"at": ts, "kind": "server", "text": text[:120]}],
                "at", ts - 1800, 20)
    elif event == "SessionEnd":
        session["phase"] = "ended"
        session["pending_tool"] = None
        session["ended_at"] = ts
        if float(session.get("last_precompact_at") or 0) > float(session.get("last_postcompact_at") or 0):
            session["last_precompact_at"] = 0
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
        new_alerts, active = evaluate(session, ts, cfg)
        wake_reason = maybe_wake(session, ts, cfg, payload) if event == "Stop" else None
        save_session(session)

    if wake_reason:
        return {"decision": "block", "reason": wake_reason,
                "systemMessage": "[%s] auto-wake: %s" % (PLUGIN_NAME, wake_reason[:300])}
    if new_alerts:
        lang = cfg["lang"]
        first = new_alerts[0]
        title = KIND_LABEL[lang][first["kind"]]
        summary = "[%s] %s: %s — %s" % (PLUGIN_NAME, title, first["evidence"], first["proposal"])
        return {
            "systemMessage": summary,
            "terminalSequence": terminal_sequence(first["kind"], first["evidence"], cfg),
        }
    return {}


# ---------------------------------------------------------------- statusline

def _line_payload(payload: dict) -> tuple:
    sid = payload.get("session_id") or ""
    if not sid:
        transcript = payload.get("transcript_path")
        if isinstance(transcript, str) and transcript.endswith(".jsonl"):
            sid = Path(transcript).stem
    workspace = payload.get("workspace") if isinstance(payload.get("workspace"), dict) else {}
    cwd = workspace.get("current_dir") or workspace.get("project_dir") or payload.get("cwd")
    ctx = payload.get("context_window") if isinstance(payload.get("context_window"), dict) else {}
    pct = ctx.get("used_percentage")
    if not isinstance(pct, (int, float)):
        used = ctx.get("total_input_tokens")
        window = ctx.get("context_window_size")
        if isinstance(used, (int, float)) and isinstance(window, (int, float)) and window > 0:
            pct = used * 100.0 / window
    return str(sid), cwd, (float(pct) if isinstance(pct, (int, float)) else None)


def _probe(payload: dict, cfg: dict, ts: float) -> dict:
    sid, cwd, pct = _line_payload(payload)
    with state_lock():
        hb = {"last_probe_at": ts, "session_id": sid}
        write_json(state_dir() / "heartbeat.json", hb)
        if not sid:
            return {}
        session = load_session(sid) or _new_session(sid, ts)
        session["last_probe_at"] = ts
        if cwd and not session.get("cwd"):
            session["cwd"] = cwd
        if payload.get("transcript_path") and valid_transcript_path(payload["transcript_path"]):
            session["transcript_path"] = payload["transcript_path"]
        if pct is not None:
            session["context_used_pct"] = pct
            if pct >= cfg["context_threshold_pct"]:
                if session.get("high_context_since") is None:
                    session["high_context_since"] = ts
            else:
                session["high_context_since"] = None
        evaluate(session, ts, cfg)
        save_session(session)
        return session


def render_line(session: dict, cfg: dict) -> str:
    lang = cfg["lang"]
    labels = KIND_LABEL[lang]
    alerts = session.get("alerts") or {}
    if alerts:
        top = sorted(alerts.items(), key=lambda kv: (-SEVERITY.get(kv[0], 1), -float(kv[1].get("since") or 0)))[0]
        kind, entry = top
        hint = KIND_PROPOSAL[lang][kind].split("：")[-1].split(": ")[-1]
        text = "%s%s ⚠ %s → %s" % (
            "监军: " if lang == "zh" else "overseer: ", labels[kind],
            sanitize_text(entry.get("evidence", "")), hint[:36])
        if len(text) > 140:
            text = text[:139] + "…"
        return "\x1b[31m%s\x1b[0m" % text
    phase = session.get("phase") or "idle"
    status = PHASE_LABEL[lang].get(phase, phase)
    if phase == "idle" and session.get("classification") in ("STOPPED-MID-TASK", "ERROR"):
        status = session["classification"]
    head = ("监军: %s" % status) if lang == "zh" else ("overseer: %s" % status)
    return "\x1b[32m%s\x1b[0m" % head


def handle_statusline() -> int:
    raw = sys.stdin.buffer.read()
    cfg = load_config()
    ts = now_ts()
    try:
        payload = json.loads(raw.decode("utf-8")) if raw.strip() else {}
        if not isinstance(payload, dict):
            payload = {}
    except (ValueError, UnicodeDecodeError):
        payload = {}

    delegate_out = b""
    sl_cfg = read_json(delegate_path(), {})
    if isinstance(sl_cfg, dict) and sl_cfg.get("delegate"):
        try:
            res = subprocess.run(str(sl_cfg["delegate"]), shell=True, input=raw,
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8)
            if res.stdout:
                delegate_out = res.stdout
        except (OSError, subprocess.SubprocessError):
            pass

    session = {}
    try:
        session = _probe(payload, cfg, ts) or {}
    except Exception:
        session = {}

    show_line = cfg.get("statusline_line", True)
    if isinstance(sl_cfg, dict) and "show_line" in sl_cfg:
        show_line = bool(sl_cfg["show_line"])
    out = delegate_out
    if show_line:
        line = render_line(session, cfg) if session else (
            "监军: 探针正常" if cfg["lang"] == "zh" else "overseer: probe ok")
        if out and not out.endswith(b"\n"):
            out += b"\n"
        out += line.encode("utf-8")
    if out:
        sys.stdout.buffer.write(out)
        if not out.endswith(b"\n"):
            sys.stdout.buffer.write(b"\n")
    return 0


# ---------------------------------------------------------------- check / CLI

def cmd_check(_args) -> int:
    cfg = load_config()
    ts = now_ts()
    sessions_dir = state_dir() / "sessions"
    printed = 0
    if sessions_dir.is_dir():
        for path in sorted(sessions_dir.glob("*.json")):
            with state_lock():
                session = read_json(path, None)
                if not isinstance(session, dict):
                    continue
                session = _normalize_session(session, str(session.get("session_id") or path.stem), ts)
                if not session:
                    continue
                if session.get("phase") == "ended" and ts - float(session.get("ended_at") or 0) > 86400:
                    continue
                evaluate(session, ts, cfg)
                save_session(session)
            line = render_line(session, cfg)
            plain = sanitize_text(re.sub(r"\x1b\[[0-9;]*m", "", line))
            sid = sanitize_text(session.get("session_id", path.stem))[:8]
            print("%s  %s" % (sid, plain))
            printed += 1
    if not printed:
        print("no sessions tracked")
    return 0


def cmd_status(args) -> int:
    cfg = load_config()
    ts = now_ts()
    rows = []
    sessions_dir = state_dir() / "sessions"
    if sessions_dir.is_dir():
        for path in sorted(sessions_dir.glob("*.json")):
            session = read_json(path, None)
            if not isinstance(session, dict):
                continue
            session = _normalize_session(session, str(session.get("session_id") or path.stem), ts)
            if not session:
                continue
            if session.get("phase") == "ended" and ts - float(session.get("ended_at") or 0) > 86400:
                continue
            alerts = session.get("alerts") or {}
            rows.append({
                "session_id": sanitize_text(session.get("session_id") or ""),
                "cwd": sanitize_text(session.get("cwd") or ""),
                "phase": session.get("phase"),
                "classification": session.get("classification"),
                "last_event": sanitize_text(session.get("last_event") or ""),
                "last_event_age": round(ts - float(session.get("last_event_at") or ts), 1),
                "context_used_pct": session.get("context_used_pct"),
                "unattended": bool(session.get("unattended")),
                "alerts": [{"kind": k, "evidence": sanitize_text(v.get("evidence") or ""),
                            "since": v.get("since"), "count": v.get("count")}
                           for k, v in alerts.items()],
                "proposal": session.get("proposal"),
            })
    if args.json:
        print(json.dumps({"sessions": rows, "config": cfg}, ensure_ascii=False, indent=2))
        return 0
    if not rows:
        print("no sessions tracked")
        return 0
    for row in rows:
        alert_text = ", ".join("%s(%s)" % (a["kind"], a["evidence"]) for a in row["alerts"]) or "ok"
        print("%s %s [%s%s] %s" % (
            "(unattended)" if row["unattended"] else "            ",
            (row["session_id"] or "?")[:8],
            row["phase"],
            "/" + row["classification"] if row.get("classification") else "",
            alert_text))
        if row.get("proposal"):
            print("    proposal: %s" % row["proposal"].get("message"))
    return 0


def cmd_unattended(args) -> int:
    ts = now_ts()
    with state_lock():
        session = load_session(args.session_id)
        if not session:
            print("no state for session %s" % args.session_id, file=sys.stderr)
            return 1
        session["unattended"] = args.mode == "on"
        session["updated_at"] = ts
        save_session(session)
    print("unattended %s for %s" % (args.mode, args.session_id))
    return 0


def cmd_config(args) -> int:
    cfg = load_config()
    if not args.set:
        print(json.dumps(cfg, ensure_ascii=False, indent=2))
        return 0
    path = state_dir() / "config.json"
    stored = read_json(path, {})
    if not isinstance(stored, dict):
        stored = {}
    for item in args.set:
        if "=" not in item:
            print("expected key=value: %s" % item, file=sys.stderr)
            return 2
        key, value = item.split("=", 1)
        if key not in DEFAULTS:
            print("unknown config key: %s" % key, file=sys.stderr)
            return 2
        try:
            stored[key] = _coerce(key, value)
        except (ValueError, TypeError):
            print("invalid value for %s: %s" % (key, value), file=sys.stderr)
            return 2
    write_json(path, stored)
    print(json.dumps(load_config(), ensure_ascii=False, indent=2))
    return 0


# ---------------------------------------------------------------- installer

def _python_command_prefix() -> str:
    exe = shutil.which("python3") or sys.executable or "python3"
    if os.name == "nt":
        return '"%s"' % exe.replace("\\", "/")
    return shlex.quote(exe)


def _runtime_dir() -> Path:
    return config_dir().joinpath(*RUNTIME_REL)


def _is_our_command(command) -> bool:
    if not isinstance(command, str):
        return False
    return "statusline/session-overseer/overseer.py" in command.replace("\\", "/")


def _settings_value_span(text: str, key: str):
    """Return (start, end) of the top-level value for key, or None."""
    depth = 0
    in_str = False
    esc = False
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if in_str:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            j = i + 1
            esc = False
            while j < n:
                if esc:
                    esc = False
                elif text[j] == "\\":
                    esc = True
                elif text[j] == '"':
                    break
                j += 1
            if depth == 1:
                try:
                    token = json.loads(text[i:j + 1])
                except ValueError:
                    token = None
                if token == key:
                    k = j + 1
                    while k < n and text[k] in " \t\n\r":
                        k += 1
                    if k < n and text[k] == ":":
                        v = k + 1
                        while v < n and text[v] in " \t\n\r":
                            v += 1
                        depth_v = 0
                        in_s = False
                        es = False
                        for end in range(v, n):
                            ch = text[end]
                            if in_s:
                                if es:
                                    es = False
                                elif ch == "\\":
                                    es = True
                                elif ch == '"':
                                    in_s = False
                            else:
                                if ch == '"':
                                    in_s = True
                                elif ch in "{[":
                                    depth_v += 1
                                elif ch in "}]":
                                    depth_v -= 1
                                    if depth_v == 0:
                                        return v, end + 1
                                elif depth_v == 0 and ch in ",}":
                                    return v, end
                        return v, n
            i = j + 1
            continue
        if c in "{[":
            depth += 1
        elif c in "}]":
            depth -= 1
        i += 1
    return None


def _splice_statusline(raw: str, entry) -> str:
    block = json.dumps(entry, ensure_ascii=False, indent=2)
    span = _settings_value_span(raw, "statusLine")
    if span:
        start, end = span
        line_start = raw.rfind("\n", 0, start) + 1
        prefix = raw[line_start:start]
        indent = prefix[:len(prefix) - len(prefix.lstrip(" \t"))]
        indented = "\n".join(indent + line if idx else line
                             for idx, line in enumerate(block.splitlines()))
        return raw[:start] + indented + raw[end:]
    body = raw.rstrip()
    trailing = "\n" if raw.endswith("\n") else ""
    if not body:
        return "{\n  \"statusLine\": %s\n}\n" % block
    if not body.endswith("}"):
        raise ValueError("settings.json does not end with an object")
    inner = body[:-1].rstrip()
    prefix = inner + "\n" if inner.endswith("{") else inner + ",\n"
    indented = "\n".join("  " + line for line in block.splitlines())
    return prefix + "  \"statusLine\": " + indented.lstrip() + "\n}" + trailing


def _remove_statusline(raw: str) -> str:
    span = _settings_value_span(raw, "statusLine")
    if not span:
        return raw
    vstart, vend = span
    key_pos = raw.rfind('"statusLine"', 0, vstart)
    if key_pos < 0:
        return raw
    line_start = raw.rfind("\n", 0, key_pos) + 1
    start = line_start if raw[line_start:key_pos].strip() == "" else key_pos
    rest = raw[vend:]
    match = re.match(r"\s*,", rest)
    if match:
        return raw[:start] + rest[match.end():]
    before = raw[:start]
    match = re.search(r",\s*$", before)
    if match:
        return before[:match.start()] + rest
    return raw[:start] + rest


def _write_settings(raw_before: str, raw_after: str, settings_path: Path) -> None:
    old = json.loads(raw_before) if raw_before.strip() else {}
    new = json.loads(raw_after)
    check = dict(old)
    check["statusLine"] = None
    new_check = dict(new)
    new_check["statusLine"] = None
    if check != new_check:
        raise ValueError("refusing to write settings.json: another key changed")
    current = settings_path.read_text(encoding="utf-8") if settings_path.exists() else ""
    if current != raw_before:
        raise ValueError("refusing to write settings.json: file changed while installing")
    backup = None
    if settings_path.exists():
        stamp = time.strftime("%Y%m%d-%H%M%S")
        backup = str(settings_path) + ".bak." + stamp
        n = 1
        while os.path.exists(backup):
            backup = "%s.bak.%s-%d" % (settings_path, stamp, n)
            n += 1
        shutil.copy2(settings_path, backup)
    settings_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(settings_path.parent), prefix=".settings.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(raw_after)
        current = settings_path.read_text(encoding="utf-8") if settings_path.exists() else ""
        if current != raw_before:
            raise ValueError("refusing to write settings.json: file changed while installing")
        os.replace(tmp, settings_path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return backup


def _parse_kv(pairs):
    out = {}
    for item in pairs or []:
        if "=" not in item:
            raise SystemExit("expected key=value: %s" % item)
        k, v = item.split("=", 1)
        out[k] = v
    return out


def cmd_install_statusline(args) -> int:
    cdir = config_dir()
    dpath = delegate_path()
    settings_path = cdir / "settings.json"
    raw = ""
    if settings_path.exists():
        raw = settings_path.read_text(encoding="utf-8")
    data = json.loads(raw) if raw.strip() else {}
    if not isinstance(data, dict):
        raise SystemExit("settings.json must contain a JSON object")
    current = data.get("statusLine") if isinstance(data.get("statusLine"), dict) else {}
    current_cmd = current.get("command") if isinstance(current.get("command"), str) else ""
    stored = read_json(dpath, {})
    if not isinstance(stored, dict):
        stored = {}
    stored = dict(stored)

    if args.uninstall:
        delegate = stored.get("delegate")
        refresh = stored.get("delegate_refresh")
        if not _is_our_command(current_cmd):
            print("statusLine is not owned by %s; nothing to do" % PLUGIN_NAME)
            return 0
        if delegate:
            entry = {"type": "command", "command": delegate}
            if isinstance(refresh, int) and refresh >= 1:
                entry["refreshInterval"] = refresh
        else:
            entry = None
        if args.dry_run:
            print("would %s statusLine" % ("restore delegate" if entry else "remove"))
            return 0
        new_raw = _splice_statusline(raw, entry) if entry else _remove_statusline(raw)
        backup = _write_settings(raw, new_raw, settings_path)
        for key in ("delegate", "show_line", "refresh", "delegate_refresh"):
            stored.pop(key, None)
        if stored:
            write_json(dpath, stored)
        elif dpath.exists():
            dpath.unlink()
        print("restored statusLine%s" % ((" (backup %s)" % backup) if backup else ""))
        return 0

    explicit = _parse_kv(args.set)
    delegate = stored.get("delegate")
    delegate_refresh = stored.get("delegate_refresh")
    refresh = stored.get("refresh")
    if current_cmd and not _is_our_command(current_cmd):
        delegate = current_cmd
        if isinstance(current.get("refreshInterval"), int) and current["refreshInterval"] >= 1:
            delegate_refresh = current["refreshInterval"]
    if isinstance(current.get("refreshInterval"), int) and current["refreshInterval"] >= 1:
        refresh = current["refreshInterval"]
    show_line = stored.get("show_line", True)
    if "delegate" in explicit:
        delegate = None if explicit["delegate"] in ("none", "") else explicit["delegate"]
        delegate_refresh = None
    if "show_line" in explicit:
        show_line = explicit["show_line"].strip().lower() not in ("0", "false", "no", "off")
    if args.refresh is not None:
        if args.refresh < 1:
            raise SystemExit("--refresh must be >= 1")
        refresh = args.refresh
    if not isinstance(refresh, int) or refresh < 1:
        refresh = load_config()["statusline_refresh_seconds"]
    if delegate is not None and not isinstance(delegate, str):
        delegate = None

    runtime_dir = _runtime_dir()
    runtime_script = runtime_dir / "overseer.py"
    source = Path(__file__).resolve()
    command = "%s %s statusline" % (_python_command_prefix(), shlex.quote(str(runtime_script)))
    if os.name == "nt":
        command = "%s \"%s\" statusline" % (
            _python_command_prefix(), str(runtime_script).replace("\\", "/"))
    entry = {"type": "command", "command": command, "refreshInterval": refresh}

    if args.dry_run:
        print("would copy %s -> %s" % (source, runtime_script))
        print("would set statusLine: %s" % json.dumps(entry, ensure_ascii=False))
        print("delegate: %s" % (delegate or "(none)"))
        return 0

    runtime_dir.mkdir(parents=True, exist_ok=True)
    if source != runtime_script.resolve():
        shutil.copy2(source, runtime_script)
    new_raw = _splice_statusline(raw, entry)
    backup = _write_settings(raw, new_raw, settings_path)
    stored.update({"delegate": delegate, "refresh": refresh, "delegate_refresh": delegate_refresh})
    if "show_line" in explicit:
        stored["show_line"] = show_line
    else:
        stored.pop("show_line", None)
    write_json(dpath, stored)
    print("installed statusLine wrapper at %s%s" % (runtime_script, (" (backup %s)" % backup) if backup else ""))
    if delegate:
        print("delegate: %s" % delegate)
    return 0


# ---------------------------------------------------------------- main

def main(argv) -> int:
    parser = argparse.ArgumentParser(prog="overseer.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("hook", help="handle one hook event from stdin")
    sub.add_parser("statusline", help="statusLine wrapper: probe, delegate, append a line")
    sub.add_parser("check", help="evaluate every tracked session once")
    p_status = sub.add_parser("status", help="list tracked sessions and alerts")
    p_status.add_argument("--json", action="store_true")
    p_unatt = sub.add_parser("unattended", help="mark a session unattended (wake allowed)")
    p_unatt.add_argument("session_id")
    p_unatt.add_argument("mode", choices=("on", "off"))
    p_cfg = sub.add_parser("config", help="show or set configuration")
    p_cfg.add_argument("--set", action="append", metavar="KEY=VALUE")
    p_inst = sub.add_parser("install-statusline", help="wrap the statusLine command")
    p_inst.add_argument("--set", action="append", metavar="KEY=VALUE",
                        help="delegate=CMD|none or show_line=true|false")
    p_inst.add_argument("--refresh", type=int, default=None)
    p_inst.add_argument("--dry-run", action="store_true")
    p_inst.add_argument("--uninstall", action="store_true")
    args = parser.parse_args(argv)

    if args.command == "hook":
        try:
            raw = sys.stdin.read()
            payload = json.loads(raw) if raw.strip() else {}
        except (ValueError, OSError):
            return 0
        try:
            result = handle_hook(payload if isinstance(payload, dict) else {})
        except Exception as exc:
            if os.environ.get("OVERSEER_DEBUG"):
                print("overseer hook error: %s" % exc, file=sys.stderr)
            return 0
        if result:
            print(json.dumps(result, ensure_ascii=False))
        return 0
    if args.command == "statusline":
        try:
            return handle_statusline()
        except Exception as exc:
            if os.environ.get("OVERSEER_DEBUG"):
                raise
            print("[%s] probe error: %s" % (PLUGIN_NAME, exc))
            return 0
    if args.command == "check":
        return cmd_check(args)
    if args.command == "status":
        return cmd_status(args)
    if args.command == "unattended":
        return cmd_unattended(args)
    if args.command == "config":
        return cmd_config(args)
    if args.command == "install-statusline":
        return cmd_install_statusline(args)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
