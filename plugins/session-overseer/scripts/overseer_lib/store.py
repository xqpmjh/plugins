"""Paths, configuration, state persistence and notifications."""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

from .constants import (BOOL_KEYS, CLASSIFICATIONS, CONTROL_CHARS, DEFAULTS,
                        PHASES, PLUGIN_NAME, STATE_VERSION)
from .notify import channel_uses_desktop, desktop_backend, desktop_message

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
        "model_id": "",
        "model_display_name": "",
        "context_window_size": None,
        "context_pct_at": 0,
        "context_high_streak": 0,
        "model_events": [],
        "last_precompact_trigger": "",
        "precompact_context_pct": None,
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
    if merged.get("last_event") in ("SubagentStop", "PreCompact", "PostCompact") and merged.get("classification"):
        cls = merged["classification"]
        if merged.get("phase") == "working":
            if cls == "WAITING-ON-USER":
                merged["phase"] = "waiting-user"
            elif cls == "WAITING-ON-QUOTA":
                merged["phase"] = "waiting-quota"
            else:
                merged["phase"] = "idle"
        if (cls == "STOPPED-MID-TASK" and merged.get("phase") == "idle"
                and not _active_subagents(merged)
                and int(merged.get("failure_streak") or 0) == 0):
            merged["classification"] = "DONE"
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


def _desktop_notify(title: str, body: str) -> None:
    backend = desktop_backend()
    try:
        if backend == "osascript":
            script = "display notification %s with title %s" % (
                json.dumps(body), json.dumps(title))
            subprocess.run(["osascript", "-e", script], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=5)
        elif backend == "notify-send":
            subprocess.run(["notify-send", title, body], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=5)
    except (OSError, subprocess.SubprocessError):
        pass


def emit_notification(session: dict, kind: str, evidence: str, proposal: str,
                      cfg: dict, ts: float, channel: str = "probe") -> None:
    title, body = desktop_message(kind, evidence, proposal, cfg["lang"])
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
    if channel_uses_desktop(channel):
        _desktop_notify(title, body)


def _active_subagents(session: dict) -> dict:
    return {aid: a for aid, a in (session.get("subagents") or {}).items()
            if not a.get("stopped_at")}


def _stop_active_subagents(session: dict, ts: float) -> None:
    for agent in (session.get("subagents") or {}).values():
        if not agent.get("stopped_at"):
            agent["stopped_at"] = ts
