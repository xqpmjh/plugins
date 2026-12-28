#!/usr/bin/env python3
"""Read history.jsonl into displayable history entries and cells.

Holds the noise filters, deduplication, project-directory matching and
transcript merge used by both the status line and the detailed list."""

import json
import math
import os
import re
import sys
import time
import unicodedata

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from peers import with_peers  # noqa: E402
from transcript import (  # noqa: E402
    agent_summaries, clean, drop_cancelled, fit, text_width, with_choices)

HIST = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"),
                    "history.jsonl")
PASTE_CACHE = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"),
                           "paste-cache")
PASTE_ENABLED = os.environ.get("CLAUDE_HISTORY_PASTE", "").lower() in ("1", "true", "yes")
LANG = os.environ.get("CLAUDE_HISTORY_LANG", "en").lower()
# "session" limits the column to the prompts of the running Claude session, so
# two sessions in one directory do not show each other's history.
SCOPE = os.environ.get("CLAUDE_HISTORY_SCOPE", "").lower()
if LANG not in ("en", "zh"):
    LANG = "en"

SEG_WIDTH = 60
UP_LEVELS = 4
SESSION_SCAN_BYTES = 4 << 20
PASTED = re.compile(r"\[Pasted text #(\d+) \+\d+ lines\]")
PASTE_LABEL = "[paste]"
IMAGE = re.compile(r"\s*\[Image #\d+\]")
# Separators the user typed after an image ("[Image #1] ，说明"); they only lead
# the text once the placeholder is gone. Not "/", "@" or "#", which start commands.
LEAD_PUNCT = frozenset("，。、；：！？,.;:!?…·-—–")
CONTENT_HASH = re.compile(r"^[0-9a-f]{8,64}$")
# A pasted shell transcript starts with the prompt line, which says nothing
# about intent. Common shapes: [user@host dir]$ cmd, user@host:~/p$ cmd,
# (venv) host:~$ cmd, $ cmd, hostname% cmd, PS C:\> cmd, C:\> cmd, and the
# Starship/powerline glyph prompts.
_ENV_PREFIX = r"(?:\([^)\s]{1,24}\)\s*)*"          # (base) (venv) prefixes
_ENV_ONE = r"(?:\([^)\s]{1,24}\)\s*)+"
_STRONG_PROMPT = (
    r"(?:"
    r"\[[^\]\s]+@[^\]]*\]\s*[#$%>]"                # [user@host dir]$
    r"|[\w.-]+@[\w.-]+(?::[^\s$#%>]*)?(?:\s+[^\s$#%>]+)*\s*[#$%>]"
    r"|(?:bash|sh|zsh|fish|dash)[-\d.]*\s*[#$]"
    r"|PS(?: [A-Za-z]:\\[^>]*)?>"
    r"|[A-Za-z]:\\[^>]*>"                          # C:\dir>
    r"|(?:➜|❯)\s"
    r")"
)
PROMPT = re.compile(
    r"^(?:" + _ENV_PREFIX + r"(?:" + _STRONG_PROMPT +
    r"|[$%](?:\s|$)"                               # weak: $ cmd, % cmd
    r"|[A-Za-z][\w.-]*%(?:\s|$)"                   # weak: hostname%
    r"|(?:λ|→)\s"                                  # weak glyphs
    r"))"
)
# Strong shapes plus an environment prefix: an inline display is the user's own
# prompt text, so weak signals would eat its subject (`CPU% is high`).
PROMPT_TRANSCRIPT = re.compile(
    r"^(?:" + _ENV_ONE + r"(?:" + _STRONG_PROMPT + r"|[$%](?:\s|$))"
    r"|" + _STRONG_PROMPT + r")"
)
# Starship and powerline prompts put the glyph at the end of a module line
# (`~/proj on  main ❯ cmd`), not at the start, so the glyph alone is not enough:
# a typed sentence can quote it too. Only a Starship-shaped head counts.
STARSHIP = re.compile(r"^[^\s]+ on\s+(?:[^\s❯➜]+\s+)*(?:➜|❯)\s")

META_WORDS = {"exit", "quit"}
# A shell command typed into the Claude prompt by mistake, with no text around it.
BARE_SHELL = re.compile(
    r"^(?:ls|pwd|cd|clear|git (?:status|diff|log|add|pull|push))(?:\s+-{1,2}[\w-]+)*$")
# Output of `git status` or `ls -l`, pasted by itself, starts with one of these.
SHELL_OUTPUT = re.compile(
    r"^(?:On branch \S+(?:$|\s+(?:Your branch|Changes|Untracked|nothing|No commits|Unmerged))|Untracked files:|Changes (?:not staged|to be committed)\b"
    r"|total \d+\s+[dl-][rwx-]{9}|[dl-][rwx-]{9}[@+]?\s)")
# Built-ins that only change the UI or session state; their arguments are
# settings values, not conversation content. Skill commands (/wrapup, ...)
# are user intent and stay visible.
UI_CMDS = {
    "/effort", "/model", "/context", "/color", "/theme", "/tui", "/fast",
    "/statusline", "/output-style", "/permissions", "/config", "/rename",
    "/compact", "/clear", "/plugins", "/plugin", "/mcp", "/doctor", "/skills",
    "/help", "/status", "/tasks", "/reload-plugins", "/reload-skills",
}
# Only the bare command is a UI action; with text it is user intent
# (`/resume find that session`).
BARE_ONLY_UI = {"/resume", "/"}
# The plugin's own pane command: opening the list must not fill it.
SELF_CMD = "/prompt-history"
SELF_SKILL_CMD = "/prompt-history-bar:prompt-history-bar"

LABELS = {
    "en": {"now": "now"},
    "zh": {"now": "刚刚"},
}

CHOICE_MARK = "↳ "
PEER_MARK = "⇄ "


def prompt_prefix_end(text):
    """End offset of a transcript's leading prompt in `text`, or 0.

    Only strong shapes count: an inline display is the user's own prompt, and
    weak signals (`CPU% is high`, `λ calculus`) are prose. Starship puts its
    glyph after the modules, so a `dir on branch ❯` head also counts.
    """
    match = PROMPT_TRANSCRIPT.match(text)
    if match:
        return match.end()
    match = STARSHIP.match(text)
    if match:
        return match.end()
    return 0


def paste_first_line(entry):
    """First non-empty line of a paste, or "" when there is nothing to preview.

    history.jsonl stores small pastes in `content` and large ones only as a
    `contentHash`; the body for the latter lives in paste-cache/<hash>.txt.
    A transcript copied from a shell opens with the prompt line, which is not
    the user's intent: the prompt is stripped and the command after it is the
    preview. A line that is only a prompt is skipped in favour of the next one.
    """
    text = ""
    if isinstance(entry, dict):
        text = str(entry.get("content") or "")
        if not text:
            digest = entry.get("contentHash")
            if isinstance(digest, str) and CONTENT_HASH.match(digest):
                try:
                    with open(os.path.join(PASTE_CACHE, digest + ".txt"),
                              encoding="utf-8", errors="replace") as fh:
                        text = fh.read(4096)
                except OSError:
                    return ""
    for line in text.splitlines():
        line = clean(line)
        probe = line + " "  # a prompt-only line lost its trailing space in clean()
        match = PROMPT.match(probe) or STARSHIP.match(probe)
        if match:
            line = line[match.end():].strip()
        if line:
            return line
    return ""


def drop_images(text):
    """Remove `[Image #N]` placeholders, and with them the separators and
    invisible characters (zero-width, NBSP, control) left leading the text."""
    out = IMAGE.sub("", text)
    if out == text:
        return out
    i = 0
    while i < len(out) and (out[i] in LEAD_PUNCT
                            or unicodedata.category(out[i])[0] in "ZC"):
        i += 1
    return out[i:]


def display_text(obj, summary=""):
    """Replace `[Pasted text #N +M lines]` with a paste preview or "[paste]".

    With a `summary` (the agent's reply line) the preview is that line.

    `[Image #N]` placeholders are dropped; only the accompanying text stays."""
    raw = drop_images(str(obj.get("display") or ""))
    if "[Pasted text" not in raw:
        return raw
    if not PASTE_ENABLED:
        return PASTED.sub(PASTE_LABEL, raw)
    pastes = obj.get("pastedContents")
    if not isinstance(pastes, dict):
        pastes = {}

    def sub(match):
        line = summary or paste_first_line(pastes.get(match.group(1)))
        return "» " + line if line else PASTE_LABEL

    return PASTED.sub(sub, raw)


# Noise kinds the detailed list still shows (tagged); the rest are keystroke
# garbage and stay out of every view.
LISTABLE = frozenset({"image", "bash", "shell", "output", "ui"})


def noise_reason(display):
    """Why an input is left out of the bar, or None if it is shown.

    Bash-mode inputs (`!...`), UI settings commands, and exit words are not
    conversation content and do not take a history slot. Neither does an input
    that is only image placeholders, a stray one- or two-character input with
    no letters, a bare shell command (`ls`, `git status`), or pasted
    `git status` / `ls -l` output. An input that is only a paste keeps its
    slot here; build_cells() drops it when it would show only `[paste]`. The
    image placeholder is dropped in display_text()."""
    text = clean(str(display or ""))
    if not clean(drop_images(text)):
        return "image"
    # A display that is only a prompt line carries no intent either.
    stripped = clean(drop_images(PASTED.sub("", text)))
    match = PROMPT.match(stripped) or STARSHIP.match(stripped)
    if match and not stripped[match.end():].strip():
        return "prompt"
    if text.startswith("!"):
        return "bash"
    # A stray keystroke or cancelled input ("`", "1", "..."): at most two
    # characters and none of them a letter or CJK character.
    if "[Pasted text" not in text and len(stripped) <= 2 and not any(c.isalpha() for c in stripped):
        return "stray"
    if text in META_WORDS:
        return "exit"
    if BARE_SHELL.match(text):
        return "shell"
    if "[Pasted text" not in text and SHELL_OUTPUT.match(text):
        return "output"
    words = text.split()
    if words[0] in (SELF_CMD, SELF_SKILL_CMD) or words[0].endswith(":" + SELF_CMD[1:]):
        return "self"
    if words[0] in UI_CMDS or (words[0] in BARE_ONLY_UI and len(words) == 1):
        return "ui"
    return None


def is_noise(display):
    return noise_reason(display) is not None


def dedup_key(obj):
    """Identity of an input for collapsing retries: its text plus its pastes.

    A resend after a dropped connection repeats the same text, so only the
    newest copy is shown. Two inputs that share a `[Pasted text ...]`
    placeholder but paste different content stay apart."""
    text = clean(drop_images(str(obj.get("display") or "")))
    pastes = obj.get("pastedContents")
    ids = []
    if isinstance(pastes, dict):
        for num in sorted(pastes, key=str):
            entry = pastes[num]
            if isinstance(entry, dict):
                ids.append((str(num), str(entry.get("contentHash") or entry.get("content") or "")))
    return text, tuple(ids)


def valid_timestamp(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False
    try:
        return math.isfinite(float(value))
    except OverflowError:
        return False


def rel_age(ts_ms):
    if not valid_timestamp(ts_ms):
        ts_ms = 0
    d = max(0.0, time.time() - ts_ms / 1000.0)
    if d < 60:
        return LABELS[LANG]["now"]
    if d < 3600:
        return "%dm" % int(d // 60)
    if d < 86400:
        return "%dh" % int(d // 3600)
    return "%dd" % int(d // 86400)


def scan_back(order, count, session=None, hidden=False):
    """One backwards pass over history.jsonl, returning {project: [entries]}.

    With `session`, only entries recorded by that session are kept. With
    `hidden`, inputs of a LISTABLE noise kind are kept too, tagged in
    obj["hidden"].

    Walking newest-first, an input that repeats the entry kept just before it
    in the same directory is skipped (see dedup_key).

    Stops early once the highest-priority directory has `count` entries, so
    the common case reads only the tail of the file.
    """
    found = dict((p, []) for p in order)
    last = {}

    def done():
        return len(found[order[0]]) >= count

    if not order or done():
        return found
    try:
        fh = open(HIST, "rb")
    except OSError:
        return found
    with fh:
        fh.seek(0, os.SEEK_END)
        pos = fh.tell()
        tail = b""

        def take(raw):
            try:
                obj = json.loads(raw)
            except ValueError:
                return False
            if not isinstance(obj, dict):
                return False
            proj = obj.get("project")
            if not isinstance(proj, str) or proj not in found:
                return False
            ts = obj.get("timestamp")
            if not valid_timestamp(ts):
                obj["timestamp"] = None
            if not isinstance(obj.get("sessionId"), str):
                obj["sessionId"] = None
            reason = noise_reason(obj.get("display"))
            if reason and hidden and reason in LISTABLE:
                obj["hidden"] = reason
                reason = None
            if (len(found[proj]) < count
                    and (session is None or obj.get("sessionId") == session)
                    and not reason):
                key = dedup_key(obj)
                if last.get(proj) != key:
                    last[proj] = key
                    found[proj].append(obj)
            return done()

        while pos > 0:
            step = min(65536, pos)
            pos -= step
            fh.seek(pos)
            chunk = fh.read(step) + tail
            lines = chunk.split(b"\n")
            tail = lines[0]
            for raw in reversed(lines[1:]):
                if raw and take(raw):
                    return found
        if tail:
            take(tail)
    return found


def session_project(session):
    """`project` of the newest history.jsonl entry recorded by `session`, or "".

    Scans at most SESSION_SCAN_BYTES backwards from the end of the file.
    """
    if not isinstance(session, str) or not session:
        return ""
    needle = session.encode("utf-8", "replace")
    try:
        fh = open(HIST, "rb")
    except OSError:
        return ""
    with fh:
        fh.seek(0, os.SEEK_END)
        pos = fh.tell()
        tail = b""
        scanned = 0

        def project_of(raw):
            if not raw or needle not in raw:
                return ""
            try:
                obj = json.loads(raw)
            except ValueError:
                return ""
            if not isinstance(obj, dict):
                return ""
            if obj.get("sessionId") == session:
                proj = obj.get("project")
                if isinstance(proj, str) and proj:
                    return proj
            return ""

        while pos > 0 and scanned < SESSION_SCAN_BYTES:
            step = min(65536, pos, SESSION_SCAN_BYTES - scanned)
            pos -= step
            scanned += step
            fh.seek(pos)
            chunk = fh.read(step) + tail
            lines = chunk.split(b"\n")
            tail = lines[0]
            for raw in reversed(lines[1:]):
                proj = project_of(raw)
                if proj:
                    return proj
        proj = project_of(tail)
        if proj:
            return proj
    return ""


def _main_worktree(root):
    """Main worktree root if `root` is the top of a linked worktree, else ""."""
    git_file = os.path.join(root, ".git")
    if not os.path.isfile(git_file):
        return ""
    try:
        with open(git_file, encoding="utf-8", errors="replace") as fh:
            line = fh.readline(4096).strip()
    except OSError:
        return ""
    if not line.startswith("gitdir:"):
        return ""
    gitdir = line[len("gitdir:"):].strip()
    if not gitdir:
        return ""
    if not os.path.isabs(gitdir):
        gitdir = os.path.join(root, gitdir)
    gitdir = os.path.normpath(gitdir)
    try:
        with open(os.path.join(gitdir, "commondir"), encoding="utf-8",
                  errors="replace") as fh:
            rel = fh.readline(4096).strip()
    except OSError:
        return ""
    if not rel:
        return ""
    common = os.path.normpath(os.path.join(gitdir, rel))
    if os.path.basename(common) != ".git":
        return ""
    main = os.path.dirname(common)
    return main if os.path.isdir(main) else ""


def candidates(start):
    """Candidate directories from `start` up to its git root.

    Both the logical path and its realpath are walked: Claude records the
    logical cwd, and a session started through a symlinked directory would
    otherwise miss its own history. Parents are only tried inside a git
    worktree (up to the directory holding `.git`); a directory with no
    `.git` above it matches only itself, so a new project in a container
    folder such as ~/Codes does not inherit the container's old prompts.
    A linked worktree also offers the main worktree root as a parent.
    """
    home = os.path.expanduser("~")
    seen, out = set(), []
    for path in (os.path.abspath(start), os.path.realpath(start)):
        chain, cur = [], path
        for _ in range(UP_LEVELS + 1):
            chain.append(cur)
            parent = os.path.dirname(cur)
            if (os.path.exists(os.path.join(cur, ".git"))
                    or parent == cur or cur == home):
                break
            cur = parent
        if not os.path.exists(os.path.join(chain[-1], ".git")):
            chain = chain[:1]
        for cur in chain:
            if cur not in seen:
                seen.add(cur)
                out.append(cur)
    for root in list(out):
        main = _main_worktree(root)
        if main:
            try:
                rel = os.path.relpath(main, os.path.realpath(root))
                alias = os.path.normpath(os.path.join(root, rel))
            except ValueError:
                alias = main
            for cur in (alias, main, os.path.realpath(main)):
                if cur not in seen:
                    seen.add(cur)
                    out.append(cur)
    return out


def collect(start, count, session=None, full=False, origin=None):
    """Entries for `start`, newest first. `full` keeps hidden kinds (tagged)
    and cuts no choice question; `origin` locates the session's history project."""
    cands = candidates(start)
    if any(_main_worktree(c) for c in cands):
        proj = session_project(origin or session)
        if proj:
            head = candidates(proj)
            cands = head + [c for c in cands if c not in head]
    found = scan_back(cands, count, session, hidden=full)
    for cand in cands:
        if found.get(cand):
            entries = with_choices(drop_cancelled(found[cand], keep=full),
                                   count, session, cut=not full)
            return with_peers(entries, count, session)
    if not session:
        return []
    return with_peers(with_choices([], count, session, cut=not full), count, session)


def build_cells(entries):
    """(text, age) per displayable entry, in the order given."""
    return [(text, age) for text, age, _ in _cells(entries)]


def _cells(entries, full=False):
    """(text, age, entry) per displayable entry, in the order given. With
    `full`, an image-only or paste-only input is kept as "[image]" / "[paste]"
    and tagged in entry["hidden"]."""
    cells = []
    summaries = agent_summaries(entries) if PASTE_ENABLED else {}
    for obj in entries:
        if obj.get("choice"):
            cells.append((CHOICE_MARK + clean(str(obj.get("display") or "")),
                          rel_age(obj.get("timestamp")), obj))
            continue
        if obj.get("peer"):
            cells.append((PEER_MARK + clean(str(obj.get("display") or "")),
                          rel_age(obj.get("timestamp")), obj))
            continue
        if is_noise(obj.get("display")) and not obj.get("hidden"):
            continue
        summary = summaries.get((obj.get("sessionId"), obj.get("timestamp") or 0), "")
        text = clean(display_text(obj, summary))
        # A bare "[paste]" placeholder says nothing; keep only inputs with
        # typed text or a readable paste preview.
        if not text.replace(PASTE_LABEL, "").strip():
            if not full:
                continue
            obj.setdefault("hidden", "paste")
            text = text or "[image]"
        # A transcript pasted inline (no `[Pasted text ...]` placeholder) keeps
        # its prompt line; the command is the useful part, the prompt is not.
        end = prompt_prefix_end(text)
        if end:
            text = text[end:].lstrip()
        if not text:
            continue
        cells.append((text, rel_age(obj.get("timestamp")), obj))
    return cells


def build(entries, total=SEG_WIDTH):
    """One line per entry, for the tmux bar."""
    segs = []
    for text, age in build_cells(entries):
        # Prefix "❯ " (2 cells), separator " · " (3), and the age also take space.
        budget = total - 2 - 3 - text_width(age)
        segs.append("❯ " + fit(text, max(1, budget)) + " · " + age)
    return segs
