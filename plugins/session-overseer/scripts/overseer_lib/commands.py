"""Statusline probe/render and operator CLI commands."""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

from .constants import (DEFAULTS, KIND_LABEL, KIND_PROPOSAL, PHASE_LABEL,
                        PLUGIN_NAME, SEVERITY)
from .detect import evaluate
from .store import (_coerce, _new_session, _normalize_session, delegate_path,
                    load_config, load_session, now_ts, read_json, sanitize_text,
                    save_session, state_dir, state_lock, valid_transcript_path,
                    write_json)

def _line_payload(payload: dict) -> tuple:
    sid = payload.get("session_id") or ""
    if not sid:
        transcript = payload.get("transcript_path")
        if isinstance(transcript, str) and transcript.endswith(".jsonl"):
            sid = Path(transcript).stem
    workspace = payload.get("workspace") if isinstance(payload.get("workspace"), dict) else {}
    cwd = workspace.get("current_dir") or workspace.get("project_dir") or payload.get("cwd")
    model = payload.get("model") if isinstance(payload.get("model"), dict) else {}
    model_id = model.get("id") if isinstance(model.get("id"), str) else ""
    display_name = model.get("display_name") if isinstance(model.get("display_name"), str) else ""
    ctx = payload.get("context_window") if isinstance(payload.get("context_window"), dict) else {}
    pct = ctx.get("used_percentage")
    window = ctx.get("context_window_size")
    if isinstance(window, bool) or not isinstance(window, (int, float)) or window <= 0:
        window = None
    else:
        window = int(window) if float(window).is_integer() else float(window)
    if not isinstance(pct, (int, float)) and window:
        used = ctx.get("total_input_tokens")
        if isinstance(used, (int, float)):
            pct = used * 100.0 / window
    return (str(sid), cwd, (float(pct) if isinstance(pct, (int, float)) else None),
            model_id, display_name, window)


def _probe(payload: dict, cfg: dict, ts: float) -> dict:
    sid, cwd, pct, model_id, display_name, window = _line_payload(payload)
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
        old_model = str(session.get("model_id") or "")
        old_window = session.get("context_window_size")
        if isinstance(old_window, bool) or not isinstance(old_window, (int, float)):
            old_window = None
        new_model = sanitize_text(model_id)[:100] if model_id else old_model
        new_window = window if window is not None else old_window
        model_changed = bool(
            (old_model and new_model != old_model)
            or (old_window is not None and new_window is not None and old_window != new_window))
        if model_changed:
            events = session.get("model_events")
            if not isinstance(events, list):
                events = []
            events.append({
                "at": ts,
                "from": old_model,
                "to": new_model,
                "from_window": old_window,
                "to_window": new_window,
                "context_used_pct": pct,
            })
            session["model_events"] = events[-20:]
            session["context_high_streak"] = 0
            session["context_pct_at"] = 0
            session["high_context_since"] = None
        session["model_id"] = new_model
        if display_name:
            session["model_display_name"] = sanitize_text(display_name)[:100]
        elif model_changed:
            session["model_display_name"] = ""
        if new_window is not None:
            session["context_window_size"] = new_window
        if pct is not None:
            session["context_used_pct"] = pct
            session["context_pct_at"] = ts
            if pct >= cfg["context_pressure_pct"]:
                if model_changed:
                    session["context_high_streak"] = 1
                else:
                    session["context_high_streak"] = int(session.get("context_high_streak") or 0) + 1
            else:
                session["context_high_streak"] = 0
            if pct >= cfg["context_threshold_pct"]:
                if session.get("high_context_since") is None or model_changed:
                    session["high_context_since"] = ts
            else:
                session["high_context_since"] = None
        evaluate(session, ts, cfg)
        save_session(session)
        return session


def _top_alert(session: dict):
    alerts = session.get("alerts") or {}
    if not alerts:
        return None
    return sorted(alerts.items(),
                  key=lambda kv: (-SEVERITY.get(kv[0], 1), -float(kv[1].get("since") or 0)))[0]


def render_line(session: dict, cfg: dict) -> str:
    lang = cfg["lang"]
    labels = KIND_LABEL[lang]
    alerts = session.get("alerts") or {}
    if alerts:
        top = _top_alert(session)
        kind = top[0]
        text = "%s%s" % ("监军: " if lang == "zh" else "overseer: ", labels.get(kind, kind))
        if len(alerts) > 1:
            text += " +%d" % (len(alerts) - 1)
        return "\x1b[31m%s\x1b[0m" % text
    phase = session.get("phase") or "idle"
    status = PHASE_LABEL[lang].get(phase, phase)
    if phase == "idle" and session.get("classification") in ("STOPPED-MID-TASK", "ERROR"):
        status = session["classification"]
    head = ("监军: %s" % status) if lang == "zh" else ("overseer: %s" % status)
    return "\x1b[32m%s\x1b[0m" % head


_SGR_RE = re.compile(r"\x1b\[[0-9;]*m")


def _cell_width(ch: str) -> int:
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def _display_width(text: str) -> int:
    plain = _SGR_RE.sub("", text)
    return sum(_cell_width(ch) for ch in plain)


def _truncate_display(text: str, max_width: int) -> str:
    if max_width <= 0:
        return ""
    if _display_width(text) <= max_width:
        return text
    limit = max_width - 1
    out = []
    width = 0
    pos = 0
    colored = False
    while pos < len(text):
        match = _SGR_RE.match(text, pos)
        if match:
            out.append(match.group(0))
            colored = True
            pos = match.end()
            continue
        ch = text[pos]
        w = _cell_width(ch)
        if width + w > limit:
            break
        out.append(ch)
        width += w
        pos += 1
    result = "".join(out) + "…"
    if colored:
        result += "\x1b[0m"
    return result


def _merge_extra_row(delegate_out: bytes, line: str):
    if not delegate_out:
        return None
    trailing = delegate_out.endswith(b"\n")
    body = delegate_out[:-1] if trailing else delegate_out
    parts = body.split(b"\n")
    if len(parts) < 2:
        return None
    last = parts[-1]
    cr = b"\r" if last.endswith(b"\r") else b""
    if cr:
        last = last[:-1]
    if last and not last.startswith(b" "):
        return None
    lead = len(last) - len(last.lstrip(b" "))
    rest = last[lead:]
    if rest:
        if lead < 2:
            return None
        line = _truncate_display(line, lead - 1)
    padding = b" " * max(0, lead - _display_width(line))
    parts[-1] = line.encode("utf-8") + padding + rest + cr
    merged = b"\n".join(parts)
    return merged + b"\n" if trailing else merged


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

    sl_cfg = read_json(delegate_path(), {})
    show_line = cfg.get("statusline_line", True)
    if isinstance(sl_cfg, dict) and "show_line" in sl_cfg:
        show_line = bool(sl_cfg["show_line"])
    delegate_out = b""
    if isinstance(sl_cfg, dict) and sl_cfg.get("delegate"):
        delegate_env = os.environ.copy()
        delegate_env["CLAUDE_STATUSLINE_EXTRA_ROWS"] = "1" if show_line else "0"
        try:
            res = subprocess.run(str(sl_cfg["delegate"]), shell=True, input=raw,
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8,
                                 env=delegate_env)
            if res.stdout:
                delegate_out = res.stdout
        except (OSError, subprocess.SubprocessError):
            pass

    session = {}
    try:
        session = _probe(payload, cfg, ts) or {}
    except Exception:
        session = {}

    out = delegate_out
    if show_line:
        line = render_line(session, cfg) if session else (
            "监军: 探针正常" if cfg["lang"] == "zh" else "overseer: probe ok")
        merged = _merge_extra_row(out, line)
        if merged is not None:
            out = merged
        else:
            if out and not out.endswith(b"\n"):
                out += b"\n"
            out += line.encode("utf-8")
    if out:
        sys.stdout.buffer.write(out)
        if not out.endswith(b"\n"):
            sys.stdout.buffer.write(b"\n")
    return 0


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
            plain = sanitize_text(_SGR_RE.sub("", line))
            sid = sanitize_text(session.get("session_id", path.stem))[:8]
            detail = ""
            top = _top_alert(session)
            if top:
                kind, entry = top
                parts = [p for p in (sanitize_text(entry.get("evidence") or ""),
                                     KIND_PROPOSAL[cfg["lang"]].get(kind, "")) if p]
                if parts:
                    detail = " — " + " — ".join(parts)
            print("%s  %s%s" % (sid, plain, detail))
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
                "model_id": sanitize_text(session.get("model_id") or ""),
                "context_window_size": session.get("context_window_size"),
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
