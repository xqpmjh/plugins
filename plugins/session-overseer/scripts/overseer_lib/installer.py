"""Statusline wrapper installation and settings.json splicing."""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import sys
import tempfile
import time
from pathlib import Path

from .constants import PLUGIN_NAME, RUNTIME_REL
from .store import (_ensure_private_dir, config_dir, delegate_path,
                    load_config, read_json, state_lock, write_json)


def _python_command_prefix() -> str:
    exe = shutil.which("python3") or sys.executable or "python3"
    if os.name == "nt":
        return '"%s"' % exe.replace("\\", "/")
    return shlex.quote(exe)


def _runtime_dir() -> Path:
    return config_dir().joinpath(*RUNTIME_REL)


def _ensure_runtime_dir(path: Path) -> None:
    if path.is_symlink():
        raise SystemExit("refusing to install into symlinked runtime directory: %s" % path)
    _ensure_private_dir(path)


def _runtime_sources():
    pkg = Path(__file__).resolve().parent
    root = pkg.parent
    modules = sorted(pkg.glob("*.py"))
    # Copy leaf modules before the entry point that imports them.
    ordered = [p for p in modules if p.name == "notify.py"]
    ordered += [p for p in modules if p.name != "notify.py"]
    sources = [(Path(pkg.name) / path.name, path) for path in ordered]
    sources.append((Path("overseer.py"), root / "overseer.py"))
    return sources


def _copy_file_atomic(source: Path, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with open(source, "rb") as src_fh:
        fd, tmp = tempfile.mkstemp(dir=str(dest.parent), prefix=".overseer-", suffix=".tmp")
        try:
            with os.fdopen(fd, "wb") as out_fh:
                shutil.copyfileobj(src_fh, out_fh)
            os.chmod(tmp, 0o644)
            os.replace(tmp, dest)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise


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


def _backup_settings(settings_path: Path, raw_before: str) -> str:
    stamp = time.strftime("%Y%m%d-%H%M%S")
    n = 0
    while True:
        suffix = "" if n == 0 else "-%d" % n
        candidate = "%s.bak.%s%s" % (settings_path, stamp, suffix)
        if os.path.lexists(candidate):
            n += 1
            continue
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
        try:
            fd = os.open(candidate, flags, 0o600)
        except FileExistsError:
            n += 1
            continue
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(raw_before)
        except Exception:
            try:
                os.unlink(candidate)
            except OSError:
                pass
            raise
        return candidate


def _write_settings(raw_before: str, raw_after: str, settings_path: Path) -> None:
    old = json.loads(raw_before) if raw_before.strip() else {}
    new = json.loads(raw_after)
    check = dict(old)
    check["statusLine"] = None
    new_check = dict(new)
    new_check["statusLine"] = None
    if check != new_check:
        raise ValueError("refusing to write settings.json: another key changed")
    with state_lock():
        current = settings_path.read_text(encoding="utf-8") if settings_path.exists() else ""
        if current != raw_before:
            raise ValueError("refusing to write settings.json: file changed while installing")
        backup = None
        if settings_path.exists():
            backup = _backup_settings(settings_path, raw_before)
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
    sources = _runtime_sources()
    command = "%s %s statusline" % (_python_command_prefix(), shlex.quote(str(runtime_script)))
    if os.name == "nt":
        command = "%s \"%s\" statusline" % (
            _python_command_prefix(), str(runtime_script).replace("\\", "/"))
    entry = {"type": "command", "command": command, "refreshInterval": refresh}

    if args.dry_run:
        for rel, src in sources:
            print("would copy %s -> %s" % (src, runtime_dir / rel))
        print("would set statusLine: %s" % json.dumps(entry, ensure_ascii=False))
        print("delegate: %s" % (delegate or "(none)"))
        return 0

    _ensure_runtime_dir(runtime_dir)
    for rel, src in sources:
        dest = runtime_dir / rel
        if dest.parent != runtime_dir:
            _ensure_runtime_dir(dest.parent)
        _copy_file_atomic(src, dest)
    new_raw = _splice_statusline(raw, entry)
    backup = _write_settings(raw, new_raw, settings_path)
    stored.update({"delegate": delegate, "refresh": refresh, "delegate_refresh": delegate_refresh})
    if "show_line" in explicit:
        stored["show_line"] = show_line
    write_json(dpath, stored)
    print("installed statusLine wrapper at %s%s" % (runtime_script, (" (backup %s)" % backup) if backup else ""))
    if delegate:
        print("delegate: %s" % delegate)
    return 0
