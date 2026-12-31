# Running-state helpers for agent-state.py: status, watch, running-start/beat, and live records.
import datetime
import fcntl
import json
import os
import re
import sys
import tempfile
import time

DEFAULT_IDLE_SECONDS = 15.0


def numeric(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return float(value)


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
    elif parent not in ("", "."):
        try:
            st = os.stat(parent)
        except OSError:
            st = None
        if st is not None and st.st_uid == os.getuid():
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
        doc = _load_doc(path)
        if doc is None:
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


def _load_doc(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            doc = json.load(f)
    except Exception:
        return None
    return doc if isinstance(doc, dict) else None


def _update_running(path, updater):
    lock_path = path + ".lock"
    with open(lock_path, "a", encoding="utf-8") as lf:
        try:
            os.chmod(lock_path, 0o600)
        except OSError:
            pass
        fcntl.flock(lf, fcntl.LOCK_EX)
        doc = _load_doc(path)
        if doc is None:
            return None
        updater(doc)
        write_json_0600(path, doc)
        return doc


def cmd_running_model(args):
    def _set(doc):
        doc["model"] = args.model or None

    try:
        _update_running(args.file, _set)
    except OSError:
        return 1
    return 0


def cmd_running_beat(args):
    doc = _load_doc(args.file)
    if doc is None:
        return 0
    interval = args.interval if args.interval and args.interval > 0 else 5.0
    while True:
        time.sleep(interval)
        if args.parent_pid and not _pid_alive(args.parent_pid):
            for p in (args.file, args.file + ".lock"):
                try:
                    os.unlink(p)
                except OSError:
                    pass
            return 0
        now = time.time()

        def _beat(doc):
            doc["heartbeat_epoch"] = now
            doc["heartbeat_ts"] = _now_iso()

        try:
            doc = _update_running(args.file, _beat)
        except OSError:
            return 1
        if doc is None:
            return 0
        agent = doc.get("agent") or ""
        label = doc.get("label")
        elapsed = max(0, int(now - float(doc.get("started_epoch") or now)))
        suffix = " (%s)" % label if label else ""
        print("agent-run: running %s%s %ds" % (agent, suffix, elapsed), file=sys.stderr, flush=True)


def _now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
