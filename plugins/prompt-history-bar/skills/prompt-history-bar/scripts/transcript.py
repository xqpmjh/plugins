#!/usr/bin/env python3
"""Read Claude Code session transcripts and derive the entries that are not
recorded in history.jsonl: choice-box answers, paste-reply summaries,
Esc-cancelled prompts and cross-session messages.

Also holds the small text helpers shared with the status line renderer."""

import hashlib
import json
import os
import re
import tempfile
import unicodedata
from datetime import datetime

CONFIG_DIR = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
CHOICES_ENABLED = os.environ.get("CLAUDE_HISTORY_CHOICES", "1").lower() not in ("0", "false", "no")
PEERS_ENABLED = os.environ.get("CLAUDE_HISTORY_PEERS", "1").lower() not in ("0", "false", "no")
CANCELLED_HIDDEN = os.environ.get("CLAUDE_HISTORY_CANCELLED", "1").lower() not in ("0", "false", "no")

ANSI = re.compile(r"\x1b\[[0-9;]*m")


def disp_width(ch):
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def text_width(text):
    return sum(disp_width(ch) for ch in ANSI.sub("", text))


def fit(text, maxw):
    out, w = [], 0
    for ch in text:
        cw = disp_width(ch)
        if w + cw > maxw:
            break
        out.append(ch)
        w += cw
    return "".join(out)


def clean(text):
    text = text.replace("\r", " ").replace("\n", " ")
    text = "".join(ch if ch >= " " or ch == "\t" else " " for ch in text)
    return " ".join(text.split())


MARKUP = re.compile(r"[*`]+|^\s*(?:#{1,6}|>|[-+])\s+")
PAIR_MS = 5000
TURN_LINE = re.compile(rb'"type"\s*:\s*"(?:user|assistant)"')


def find_transcript(session):
    """Path of `<config>/projects/*/<session>.jsonl`, or None."""
    if not isinstance(session, str) or not re.fullmatch(r"[\w-]{8,64}", session):
        return None
    root = os.path.join(CONFIG_DIR, "projects")
    try:
        dirs = os.listdir(root)
    except OSError:
        return None
    for name in dirs:
        path = os.path.join(root, name, session + ".jsonl")
        if os.path.isfile(path):
            return path
    return None


def _iso_ms(stamp):
    try:
        return datetime.fromisoformat(str(stamp).replace("Z", "+00:00")).timestamp() * 1000
    except ValueError:
        return None


def _first_text(obj):
    """First non-empty line of an assistant record's text blocks, markup removed."""
    content = (obj.get("message") or {}).get("content")
    if not isinstance(content, list):
        return ""
    for block in content:
        if isinstance(block, dict) and block.get("type") == "text":
            for line in str(block.get("text") or "").splitlines():
                line = clean(MARKUP.sub("", line))
                if line:
                    return line
    return ""


def transcript_replies(path, oldest_ms):
    """[(prompt time in ms, first reply line)] for typed prompts newer than
    `oldest_ms - PAIR_MS`, read backwards from the end of the transcript.

    A reply is the first assistant text after a typed prompt and before the
    next one; it is "" while the agent has not written text yet."""
    out, reply = [], ""
    try:
        fh = open(path, "rb")
    except OSError:
        return out
    with fh:
        fh.seek(0, os.SEEK_END)
        pos, tail = fh.tell(), b""
        while pos > 0:
            step = min(1 << 20, pos)
            pos -= step
            fh.seek(pos)
            lines = (fh.read(step) + tail).split(b"\n")
            tail = lines[0] if pos > 0 else b""
            for raw in reversed(lines[1:] if pos > 0 else lines):
                if not TURN_LINE.search(raw):
                    continue
                try:
                    obj = json.loads(raw)
                except ValueError:
                    continue
                if obj.get("isSidechain"):
                    continue
                if obj.get("type") == "assistant":
                    reply = _first_text(obj) or reply
                elif obj.get("promptSource") == "typed":
                    ms = _iso_ms(obj.get("timestamp"))
                    if ms is not None:
                        out.append((ms, reply))
                        if ms < oldest_ms - PAIR_MS:
                            return out
                    reply = ""
    return out


def agent_summaries(entries):
    """{(sessionId, timestamp): reply line} for entries that contain a paste.

    Prompts are paired with transcript records by time (they differ by well
    under a second); a pair further apart than PAIR_MS is ignored."""
    wanted = {}
    for obj in entries:
        if "[Pasted text" in str(obj.get("display") or ""):
            wanted.setdefault(obj.get("sessionId"), []).append(obj.get("timestamp") or 0)
    found = {}
    for session, stamps in wanted.items():
        path = find_transcript(session)
        if not path:
            continue
        replies = transcript_replies(path, min(stamps))
        for stamp in stamps:
            ms, reply = min(replies, key=lambda r: abs(r[0] - stamp), default=(None, ""))
            if reply and ms is not None and abs(ms - stamp) <= PAIR_MS:
                found[(session, stamp)] = reply
    return found


CHOICE_SCAN_BYTES = 4 << 20
CHOICE_SESSIONS = 3
CHOICE_QUESTION_W = 16
RECOMMENDED = re.compile(r"\s*[（(](?:推荐|recommended)[）)]\s*$", re.I)


def choice_text(answers, cut=True):
    """`question → answer` per answered question, joined by " / ". With `cut`
    the question is cut to CHOICE_QUESTION_W cells so the answer survives a
    narrow column; a trailing "(Recommended)" tag on the answer is dropped."""
    parts = []
    for question, answer in answers.items():
        answer = RECOMMENDED.sub("", clean(str(answer)))
        if not answer:
            continue
        question = clean(str(question)).rstrip("？?：: ")
        if cut and text_width(question) > CHOICE_QUESTION_W:
            question = fit(question, CHOICE_QUESTION_W - 1) + "…"
        parts.append(f"{question} → {answer}" if question else answer)
    return " / ".join(parts)


def transcript_choices(path, oldest_ms, limit, cut=True):
    """[(time in ms, "question → answer" text)] of AskUserQuestion answers,
    newest first.

    A choice-box answer is a user reply that history.jsonl never records; it
    exists only as a tool result with `toolUseResult.answers` in the session
    transcript. Reads backwards from the end, at most CHOICE_SCAN_BYTES, and
    stops at an answer older than `oldest_ms` or after `limit` answers."""
    out = []
    try:
        fh = open(path, "rb")
    except OSError:
        return out
    with fh:
        fh.seek(0, os.SEEK_END)
        pos, tail, scanned = fh.tell(), b"", 0
        while pos > 0 and scanned < CHOICE_SCAN_BYTES:
            step = min(1 << 20, pos)
            pos -= step
            scanned += step
            fh.seek(pos)
            lines = (fh.read(step) + tail).split(b"\n")
            tail = lines[0] if pos > 0 else b""
            for raw in reversed(lines[1:] if pos > 0 else lines):
                if b'"answers"' not in raw:
                    continue
                try:
                    obj = json.loads(raw)
                except ValueError:
                    continue
                result = obj.get("toolUseResult")
                answers = result.get("answers") if isinstance(result, dict) else None
                if obj.get("type") != "user" or obj.get("isSidechain") or not isinstance(answers, dict):
                    continue
                ms = _iso_ms(obj.get("timestamp"))
                text = choice_text(answers, cut)
                if ms is None or not text:
                    continue
                if ms < oldest_ms:
                    return out
                out.append((ms, text))
                if len(out) >= limit:
                    return out
    return out


def with_choices(entries, count, session=None, cut=True):
    """`entries` (newest first) with the session's choice-box answers merged in
    by time and cut back to `count`. Answers become pseudo entries flagged
    `choice`. Sessions: `session` if given, else the newest ones in `entries`."""
    if not CHOICES_ENABLED:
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
        for ms, text in transcript_choices(path, oldest, count, cut):
            merged.append({"display": text, "timestamp": ms, "sessionId": sid,
                           "choice": True})
    merged.sort(key=lambda o: o.get("timestamp") or 0, reverse=True)
    return merged[:count]


INTERRUPT = "[Request interrupted by user]"


def _turn_text(obj):
    content = (obj.get("message") or {}).get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(str(b.get("text") or "") for b in content
                       if isinstance(b, dict) and b.get("type") == "text")
    return ""


def _did_work(obj):
    """True when an assistant record has reply text or a tool call."""
    content = (obj.get("message") or {}).get("content")
    return isinstance(content, list) and any(
        isinstance(b, dict) and b.get("type") in ("text", "tool_use") for b in content)


def transcript_cancelled(path, oldest_ms):
    """Times in ms of typed prompts that were cancelled with Esc before the agent
    wrote any text or called any tool.

    The transcript has no link from an interrupt to its prompt, so it is read
    backwards: an interrupt record arms the check, assistant records with text
    or a tool call disarm it, and the next typed prompt reached while still
    armed was cancelled. Stops at a prompt older than `oldest_ms - PAIR_MS`.
    The "for tool use" interrupt (a rejected tool call) is not a cancel."""
    out, armed, worked = [], False, False
    try:
        fh = open(path, "rb")
    except OSError:
        return out
    with fh:
        fh.seek(0, os.SEEK_END)
        pos, tail, scanned = fh.tell(), b"", 0
        while pos > 0 and scanned < CHOICE_SCAN_BYTES:
            step = min(1 << 20, pos)
            pos -= step
            scanned += step
            fh.seek(pos)
            lines = (fh.read(step) + tail).split(b"\n")
            tail = lines[0] if pos > 0 else b""
            for raw in reversed(lines[1:] if pos > 0 else lines):
                if not TURN_LINE.search(raw):
                    continue
                try:
                    obj = json.loads(raw)
                except ValueError:
                    continue
                if obj.get("isSidechain"):
                    continue
                if obj.get("type") == "assistant":
                    worked = worked or _did_work(obj)
                elif obj.get("promptSource") == "typed":
                    ms = _iso_ms(obj.get("timestamp"))
                    if ms is not None:
                        if armed and not worked:
                            out.append(ms)
                        if ms < oldest_ms - PAIR_MS:
                            return out
                    armed = worked = False
                elif _turn_text(obj).startswith(INTERRUPT):
                    armed, worked = True, False
    return out


def drop_cancelled(entries, keep=False):
    """`entries` without the inputs the user cancelled with Esc right after
    sending them; with `keep` they stay, tagged hidden="cancelled". Looks at the newest CHOICE_SESSIONS sessions only; an entry
    is matched to its transcript prompt by time (within PAIR_MS)."""
    if not CANCELLED_HIDDEN or not entries:
        return entries
    sessions = []
    for obj in entries:
        sid = obj.get("sessionId")
        if sid not in sessions and len(sessions) < CHOICE_SESSIONS:
            sessions.append(sid)
    oldest = min(o.get("timestamp") or 0 for o in entries)
    gone = set()
    for sid in sessions:
        path = find_transcript(sid)
        if not path:
            continue
        stamps = transcript_cancelled(path, oldest)
        for idx, obj in enumerate(entries):
            ts = obj.get("timestamp")
            if obj.get("sessionId") == sid and ts and any(abs(ms - ts) <= PAIR_MS for ms in stamps):
                gone.add(idx)
    if keep:
        for i in gone:
            entries[i]["hidden"] = "cancelled"
        return entries
    return [o for i, o in enumerate(entries) if i not in gone]


CROSS_MSG = re.compile(r"<cross-session-message\b([^>]*)>(.*?)</cross-session-message>", re.S)
FROM_NAME = re.compile(r'\bfrom-name="([^"]*)"')
# Backwards scan window for cross-session messages; choices and cancels use
# CHOICE_SCAN_BYTES.
PEER_SCAN_BYTES = 64 << 20


def peer_display(origin, text):
    """`@name: first line` of a cross-session message, or "" when unreadable.

    The body comes from the record's `origin.body`, falling back to the
    `<cross-session-message>` block; the name from `origin.name` or the
    block's `from-name` attribute."""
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


def _state_dir():
    """Private state directory (0700), avoiding a predictable /tmp path."""
    path = os.path.join(tempfile.gettempdir(),
                        "claude-history-bar-%d" % os.getuid())
    try:
        if os.path.islink(path) or (os.path.exists(path) and not os.path.isdir(path)):
            return None
        os.makedirs(path, mode=0o700, exist_ok=True)
        if os.lstat(path).st_uid != os.getuid():
            return None
    except OSError:
        return None
    return path


def _peer_cache_path(path):
    state = _state_dir()
    if not state:
        return None
    key = hashlib.sha1(os.path.realpath(path).encode("utf-8", "surrogateescape")).hexdigest()
    return os.path.join(state, "peers-" + key)


def _load_peer_cache(path, ident):
    cpath = _peer_cache_path(path)
    if not cpath:
        return None
    try:
        with open(cpath, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return None
    if (not isinstance(data, dict) or data.get("version") != 1
            or data.get("file") != list(ident)):
        return None
    items = data.get("peers")
    if not isinstance(items, list):
        return None
    out = []
    for item in items:
        if (not isinstance(item, list) or len(item) != 2
                or not isinstance(item[0], (int, float))
                or not isinstance(item[1], str)):
            return None
        out.append((item[0], item[1]))
    return out


def _store_peer_cache(path, ident, peers):
    cpath = _peer_cache_path(path)
    if not cpath:
        return
    tmp = "%s.%d.tmp" % (cpath, os.getpid())
    data = {"version": 1, "file": list(ident),
            "peers": [list(peer) for peer in peers]}
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False)
        os.replace(tmp, cpath)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def _scan_peers(path):
    """[(time in ms, "@name: first line")] of cross-session messages in the
    last PEER_SCAN_BYTES of `path`, newest first, or None when unreadable."""
    out = []
    try:
        fh = open(path, "rb")
    except OSError:
        return None
    with fh:
        fh.seek(0, os.SEEK_END)
        pos, tail, scanned = fh.tell(), b"", 0
        while pos > 0 and scanned < PEER_SCAN_BYTES:
            step = min(1 << 20, pos)
            pos -= step
            scanned += step
            fh.seek(pos)
            lines = (fh.read(step) + tail).split(b"\n")
            tail = lines[0] if pos > 0 else b""
            for raw in reversed(lines[1:] if pos > 0 else lines):
                if b'"peer"' not in raw and b"cross-session-message" not in raw:
                    continue
                try:
                    obj = json.loads(raw)
                except ValueError:
                    continue
                if obj.get("type") != "user" or obj.get("isSidechain"):
                    continue
                if obj.get("promptSource") == "typed":
                    continue
                origin = obj.get("origin")
                text = _turn_text(obj)
                if not CROSS_MSG.search(text) and (
                        "<agent-message" in text or not (
                            isinstance(origin, dict) and origin.get("kind") == "peer"
                            and origin.get("fromMode") == "prompting")):
                    continue
                display = peer_display(origin if isinstance(origin, dict) else {}, text)
                ms = _iso_ms(obj.get("timestamp"))
                if ms is None or not display:
                    continue
                out.append((ms, display))
    return out


def transcript_peers(path, oldest_ms, limit):
    """[(time in ms, "@name: first line")] of cross-session messages received
    by this session, newest first.

    Another Claude Code session sends a message as a user record with
    `origin.kind == "peer"` (or a `<cross-session-message>` block), which
    history.jsonl never records. Subagent hand-backs (`<agent-message>`)
    and typed prompts are not included. The scan covers the last
    PEER_SCAN_BYTES and is cached under the state directory by file size,
    mtime and inode; stops at a message older than `oldest_ms` or after
    `limit` messages."""
    try:
        st = os.stat(path)
    except OSError:
        return []
    ident = (st.st_size, st.st_mtime_ns, st.st_ino)
    peers = _load_peer_cache(path, ident)
    if peers is None:
        peers = _scan_peers(path)
        if peers is None:
            return []
        try:
            st2 = os.stat(path)
        except OSError:
            st2 = None
        if st2 is not None and (st2.st_size, st2.st_mtime_ns, st2.st_ino) == ident:
            _store_peer_cache(path, ident, peers)
    out = []
    for ms, display in peers:
        if ms < oldest_ms:
            break
        out.append((ms, display))
        if len(out) >= limit:
            break
    return out


def with_peers(entries, count, session=None):
    """`entries` (newest first) with cross-session messages merged in by time
    and cut back to `count`. Messages become pseudo entries flagged `peer`.
    Sessions: `session` if given, else the newest ones in `entries`."""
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
