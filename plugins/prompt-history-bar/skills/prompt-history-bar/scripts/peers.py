#!/usr/bin/env python3
"""Read cross-session messages from Claude Code session transcripts."""

import hashlib
import json
import os
import re

from transcript import (
    CHOICE_SESSIONS, PEERS_ENABLED, _iso_ms, _state_dir, _turn_text, clean,
    find_transcript)

CROSS_MSG = re.compile(r"<cross-session-message\b([^>]*)>(.*?)</cross-session-message>", re.S)
FROM_NAME = re.compile(r'\bfrom-name="([^"]*)"')
# Backwards scan window for cross-session messages; choices and cancels use
# CHOICE_SCAN_BYTES.
PEER_SCAN_BYTES = 64 << 20


def peer_display(origin, text):
    """`@name: first line` from `origin`/the tag block, or "" when unreadable."""
    match = CROSS_MSG.search(text)
    name = body = ""
    if isinstance(origin, dict):
        name = str(origin.get("name") or "")
        body = str(origin.get("body") or "")
    if match:
        if not name:
            attr = FROM_NAME.search(match.group(1))
            name = attr.group(1) if attr else ""
        if not body:
            body = match.group(2)
    line = ""
    for raw in body.splitlines():
        line = clean(raw)
        if line:
            break
    if not line:
        return ""
    name = clean(name).lstrip("@")
    return "@%s: %s" % (name, line) if name else line



def _peer_cache_path(path):
    state = _state_dir()
    if not state:
        return None
    key = hashlib.sha1(os.path.realpath(path).encode("utf-8", "surrogateescape")).hexdigest()
    return os.path.join(state, "peers-" + key)


def _load_peer_cache(path):
    """(file_id, scanned_to, peers[(off, ms, display)]) or None."""
    cpath = _peer_cache_path(path)
    if not cpath:
        return None
    try:
        with open(cpath, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict) or data.get("version") != 2:
        return None
    ident, scanned_to, items = data.get("file"), data.get("scanned_to"), data.get("peers")
    if (not isinstance(ident, list) or len(ident) != 3
            or not all(isinstance(v, int) for v in ident)
            or not isinstance(scanned_to, int) or scanned_to < 0
            or not isinstance(items, list)):
        return None
    peers = []
    for item in items:
        if (not isinstance(item, list) or len(item) != 3
                or not isinstance(item[0], int) or not isinstance(item[1], (int, float))
                or not isinstance(item[2], str)):
            return None
        peers.append((item[0], item[1], item[2]))
    return tuple(ident), scanned_to, peers


def _store_peer_cache(path, ident, scanned_to, peers):
    cpath = _peer_cache_path(path)
    if not cpath:
        return
    tmp = "%s.%d.tmp" % (cpath, os.getpid())
    data = {"version": 2, "file": list(ident), "scanned_to": scanned_to,
            "peers": [list(peer) for peer in peers]}
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            pass
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False)
        os.replace(tmp, cpath)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def _peer_of(raw):
    """(time in ms, "@name: first line") for one transcript line, or None."""
    if b'"peer"' not in raw and b"cross-session-message" not in raw:
        return None
    try:
        obj = json.loads(raw)
    except ValueError:
        return None
    if not isinstance(obj, dict) or obj.get("type") != "user" or obj.get("isSidechain"):
        return None
    if obj.get("promptSource") == "typed":
        return None
    origin = obj.get("origin")
    text = _turn_text(obj)
    if not CROSS_MSG.search(text) and (
            "<agent-message" in text or not (
                isinstance(origin, dict) and origin.get("kind") == "peer"
                and origin.get("fromMode") == "prompting")):
        return None
    display = peer_display(origin if isinstance(origin, dict) else {}, text)
    ms = _iso_ms(obj.get("timestamp"))
    if ms is None or not display:
        return None
    return ms, display


def _scan_peer_lines(fh, start, size, skip_partial):
    """New (offset, ms, display) entries from `start` to EOF-ish `size`,
    plus the offset after the last complete line read."""
    fh.seek(start)
    if skip_partial and start > 0:
        fh.readline()
    out = []
    scanned_to = fh.tell()
    while True:
        off = fh.tell()
        raw = fh.readline()
        if not raw:
            break
        if not raw.endswith(b"\n"):
            break
        scanned_to = fh.tell()
        peer = _peer_of(raw)
        if peer:
            out.append((off, peer[0], peer[1]))
        if scanned_to >= size:
            break
    return out, scanned_to


def _scan_peer_window(path, st):
    """Full scan of the last PEER_SCAN_BYTES of `path`."""
    start = max(0, st.st_size - PEER_SCAN_BYTES)
    try:
        fh = open(path, "rb")
    except OSError:
        return None, 0
    with fh:
        peers, scanned_to = _scan_peer_lines(fh, start, st.st_size, start > 0)
    return peers, scanned_to


def transcript_peers(path, oldest_ms, limit):
    """Newest-first [(ms, "@name: first line")] of cross-session messages in
    the last PEER_SCAN_BYTES, with an incremental per-file cache."""
    try:
        st = os.stat(path)
    except OSError:
        return []
    ident = (st.st_size, st.st_mtime_ns, st.st_ino)
    window_start = max(0, st.st_size - PEER_SCAN_BYTES)
    cached = _load_peer_cache(path)
    peers = None
    if cached and cached[0][2] == st.st_ino:
        old_size, old_mtime, _ = cached[0]
        old_to, old_peers = cached[1], cached[2]
        if old_size == st.st_size and old_mtime == st.st_mtime_ns:
            peers = [p for p in old_peers if p[0] >= window_start]
        elif old_size < st.st_size:
            base = [p for p in old_peers if p[0] >= window_start]
            start, skip_partial = old_to, False
            if start < window_start:
                base, start, skip_partial = [], window_start, True
            try:
                fh = open(path, "rb")
            except OSError:
                return []
            with fh:
                added, scanned_to = _scan_peer_lines(fh, start, st.st_size, skip_partial)
            peers = sorted(base + added, key=lambda p: p[0])
            try:
                st2 = os.stat(path)
            except OSError:
                st2 = None
            if st2 is not None and (st2.st_size, st2.st_mtime_ns, st2.st_ino) == ident:
                _store_peer_cache(path, ident, scanned_to, peers)
    if peers is None:
        peers, scanned_to = _scan_peer_window(path, st)
        if peers is None:
            return []
        try:
            st2 = os.stat(path)
        except OSError:
            st2 = None
        if st2 is not None and (st2.st_size, st2.st_mtime_ns, st2.st_ino) == ident:
            _store_peer_cache(path, ident, scanned_to, peers)
    out = []
    for _, ms, display in reversed(peers):
        if ms < oldest_ms:
            break
        out.append((ms, display))
        if len(out) >= limit:
            break
    return out


def with_peers(entries, count, session=None):
    """Merge cross-session messages into `entries` by time, cut to `count`."""
    if not PEERS_ENABLED:
        return entries
    sessions = [session] if session else []
    for obj in entries:
        sid = obj.get("sessionId")
        if sid not in sessions and len(sessions) < CHOICE_SESSIONS:
            sessions.append(sid)
    oldest = (entries[-1].get("timestamp") or 0) if len(entries) >= count else 0
    merged = list(entries)
    for sid in sessions:
        path = find_transcript(sid)
        if not path:
            continue
        for ms, text in transcript_peers(path, oldest, count):
            merged.append({"display": text, "timestamp": ms, "sessionId": sid,
                           "peer": True})
    merged.sort(key=lambda o: o.get("timestamp") or 0, reverse=True)
    return merged[:count]
