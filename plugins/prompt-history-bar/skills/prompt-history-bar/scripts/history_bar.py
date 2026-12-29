#!/usr/bin/env python3
"""Render recent prompts for the current project as a right-side status line column.

    history_bar.py --statusline <dir>   # read left lines from stdin, print full rows
    history_bar.py <dir> [count]        # single line for tmux status bars
    history_bar.py --full <dir> [limit] [--session ID] [--origin ID]
                                        # JSON session groups, newest first

Data source: <config>/history.jsonl, which Claude Code writes as you type.
The file is read backwards in blocks, so cost does not grow with its size.
If the exact project has no entries, parent directories are tried up to the git
root (at most four levels, both the logical path and its realpath). Without a
.git above it, a directory matches only itself.

Paste previews are opt-in: set CLAUDE_HISTORY_PASTE=1. A paste is then shown as
the first line of the agent's reply in the session transcript, or, without a
reply, the first line of the pasted content (read from <config>/paste-cache).
Otherwise a paste is shown as "[paste]" next to typed text, and a paste-only
input is skipped.
"""

import json
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from entries import (  # noqa: E402
    SCOPE, SEG_WIDTH, _cells, build, build_cells, collect, is_noise,
    paste_first_line, prompt_prefix_end, valid_timestamp)
from transcript import (  # noqa: E402
    ANSI, _state_dir, clean, disp_width, fit, text_width)

COL_GAP = 6
LEFT_GAP = 3
STYLE = os.environ.get("CLAUDE_HISTORY_STYLE", "\033[3;38;5;111m")
RESET = "\033[0m"
MIN_TWO_COL = 36
MIN_TWO_COL_CAP = 52
MAX_COLS = 5


def tmux_escape(text):
    return text.replace("#", "##")


def wrap(text, width):
    """Split `text` into lines of at most `width` cells. Breaks at a space when
    that leaves the line nearly full; otherwise (CJK, long words) mid-text."""
    lines, cur, curw = [], "", 0
    for ch in text:
        cw = disp_width(ch)
        if curw + cw > width:
            cut = cur.rfind(" ")
            if ch != " " and cut > 0 and curw - text_width(cur[:cut]) <= width // 3:
                lines.append(cur[:cut])
                cur = cur[cut + 1:]
            else:
                lines.append(cur)
                cur = ""
            curw = text_width(cur)
        if ch == " " and not cur:
            continue
        cur += ch
        curw += cw
    if cur or not lines:
        lines.append(cur)
    return lines


def cell_lines(text, age, col_w, max_lines):
    """Lines of one history entry in a column `col_w` cells wide.

    The text wraps onto up to `max_lines` lines (continuations are indented
    under the text); the age ends the last line. Only when the text needs more
    lines than that is it cut, and the cut is marked with "…"."""
    inner = max(1, col_w - 2)
    suffix = " · " + age
    sw = text_width(suffix)
    chunks = wrap(text, inner)
    if len(chunks) > max_lines:
        chunks = chunks[:max_lines]
        chunks[-1] = fit(chunks[-1], max(0, inner - sw - 1)) + "…"
    elif text_width(chunks[-1]) + sw > inner:
        if len(chunks) < max_lines:
            chunks.append("")
            suffix = suffix.lstrip()
        else:
            chunks[-1] = fit(chunks[-1], max(0, inner - sw - 1)) + "…"
    chunks[-1] += suffix
    return [("❯ " if i == 0 else "  ") + c for i, c in enumerate(chunks)]


def column_lines(cells, rows, col_w):
    """Stack the entries of one column (oldest first) into at most `rows` lines.

    Every entry gets one line; spare lines go to the newest entries first, so
    a long prompt wraps when the column has room and is cut with "…" only when
    it does not."""
    cells = cells[-rows:]
    spare = rows - len(cells)
    alloc = [1] * len(cells)
    for i in range(len(cells) - 1, -1, -1):
        if spare <= 0:
            break
        want = len(cell_lines(cells[i][0], cells[i][1], col_w, rows))
        extra = min(want - 1, spare)
        alloc[i] += extra
        spare -= extra
    out = []
    for (text, age), n in zip(cells, alloc):
        out.extend(cell_lines(text, age, col_w, n))
    return out


def _session_key():
    """Width cache is per pane/session; one window must not reuse another's."""
    raw = (os.environ.get("TMUX_PANE") or os.environ.get("ITERM_SESSION_ID")
           or os.environ.get("TERM_SESSION_ID") or "default")
    return re.sub(r"[^A-Za-z0-9_.-]", "_", raw)


def _note(width, source):
    """With DEBUG=1, append each render's width source under the state dir."""
    if not os.environ.get("DEBUG"):
        return
    path = _state_dir()
    if not path:
        return
    try:
        with open(os.path.join(path, "debug.log"), "a") as fh:
            fh.write("%s %s width=%s source=%s\n"
                     % (time.strftime("%Y-%m-%d %H:%M:%S"), _session_key(),
                        width, source))
    except OSError:
        pass


def _cache_path():
    path = _state_dir()
    return os.path.join(path, "width-" + _session_key()) if path else None


def _cached_width():
    path = _cache_path()
    if not path:
        return 0
    try:
        with open(path) as fh:
            width = int(fh.read().strip())
    except (OSError, ValueError):
        return 0
    return width if 0 < width < 4096 else 0


def _remember_width(width):
    path = _cache_path()
    if not path:
        return
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            pass
        with os.fdopen(fd, "w") as fh:
            fh.write(str(width))
    except OSError:
        pass


def tty_width():
    """Width of the controlling terminal, when the status line process has one."""
    try:
        fd = os.open("/dev/tty", os.O_RDONLY | getattr(os, "O_NOCTTY", 0))
    except OSError:
        return 0
    try:
        import fcntl
        import struct
        import termios
        data = fcntl.ioctl(fd, termios.TIOCGWINSZ, b"\0" * 8)
        cols = struct.unpack("HHHH", data)[1]
        return cols if cols > 0 else 0
    except (OSError, ImportError, ValueError):
        return 0
    finally:
        os.close(fd)


def pane_width():
    """Terminal width: forced, tmux, COLUMNS, /dev/tty, cached, then 120."""
    import shutil

    forced = os.environ.get("CLAUDE_HISTORY_WIDTH")
    if forced:
        try:
            forced_w = int(forced)
            if forced_w > 0:
                _note(forced_w, "env")
                return forced_w
        except ValueError:
            pass

    pane = os.environ.get("TMUX_PANE")
    in_tmux = bool(pane or os.environ.get("TMUX"))
    exes = [shutil.which("tmux"), "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
    variants = []
    if pane:
        variants.append(["-t", pane])
    if in_tmux:
        # Without TMUX_PANE fall back to the current client, but only when
        # actually inside tmux; otherwise this returns another pane's width.
        variants.append([])
    for exe in exes:
        if not exe or not os.path.exists(exe):
            continue
        for fmt in ("#{pane_width}", "#{client_width}"):
            for extra in variants:
                try:
                    res = subprocess.run(
                        [exe, "display-message", "-p"] + extra + [fmt],
                        capture_output=True, text=True, timeout=3,
                        stdin=subprocess.DEVNULL,
                    )
                    width = int(res.stdout.strip())
                    if width > 0:
                        _remember_width(width)
                        _note(width, "tmux %s %s" % (fmt, " ".join(extra) or "-"))
                        return width
                except (OSError, ValueError, subprocess.SubprocessError):
                    continue

    try:
        width = int(os.environ.get("COLUMNS") or 0)
    except ValueError:
        width = 0
    if width > 0:
        _note(width, "COLUMNS")
        return width

    width = tty_width()
    if width > 0:
        _remember_width(width)
        _note(width, "tty")
        return width

    cached = _cached_width()
    if cached:
        _note(cached, "cached")
        return cached
    _note(120, "default")
    return 120


def clamp(text, maxw):
    if text_width(text) <= maxw:
        return text
    return fit(text, maxw - 1) + "…"


def pad_to(text, target):
    return text + " " * max(0, target - text_width(text))


def middle_elide(text, maxw):
    """Keep the head and tail, elide the middle; best for paths."""
    if text_width(text) <= maxw:
        return text
    if maxw < 14:
        return fit(ANSI.sub("", text), maxw)
    # Strip color before slicing so an SGR sequence cannot be cut in half.
    text = ANSI.sub("", text)
    if text_width(text) <= maxw:
        return text
    head = fit(text, 12)
    keep = maxw - text_width(head) - 1
    tail, w = [], 0
    for ch in reversed(text):
        cw = disp_width(ch)
        if w + cw > keep:
            break
        tail.append(ch)
        w += cw
    return head + "…" + "".join(reversed(tail))


def render_statusline(lefts, project, session=None, extra_rows=0):
    """Print `lefts` (one list item per row) with the history column on the right.

    `session` is the Claude session id; it only filters when
    CLAUDE_HISTORY_SCOPE=session. `extra_rows` adds blank-left rows so a
    wrapping status line command can place its own rows in their left cells.
    """
    try:
        extra_rows = max(0, int(extra_rows))
    except (TypeError, ValueError):
        extra_rows = 0
    while lefts and not lefts[-1]:
        lefts.pop()
    if not lefts:
        return

    rows = len(lefts) + extra_rows
    width = pane_width()
    # Column minimum scales with pane width (36..52): narrow panes get more columns, wide ones stay readable.
    min_col = max(MIN_TWO_COL, min(MIN_TWO_COL_CAP, width // 6))
    scoped = session if SCOPE == "session" and session else None
    max_cols = min(MAX_COLS, max(1, (width + COL_GAP) // (min_col + COL_GAP)))
    entries = collect(project, rows * max_cols, scoped, origin=session)
    cells = build_cells(entries) if entries else []
    cells.reverse()  # oldest first, newest at the bottom
    # Left rows are elided only when they would squeeze the history columns
    # below a readable minimum. The floor is a third of the pane (16..45
    # cells), so narrow panes behave as before.
    floor = max(16, min(45, width // 3))
    want = min(MAX_COLS, (len(cells) + rows - 1) // rows) if cells else 0
    reserve = want * min_col + (want - 1) * COL_GAP if want else 0
    natural = max(text_width(left) for left in lefts)
    limit = max(floor, min(natural, width - LEFT_GAP - reserve))
    lefts = [middle_elide(left, limit) for left in lefts]
    if not cells:
        print("\n".join(lefts + [""] * extra_rows))
        return

    max_left = max(text_width(left) for left in lefts)
    avail = width - max_left - LEFT_GAP
    fit_cols = max(1, (avail + COL_GAP) // (min_col + COL_GAP))
    ncols = min(want, fit_cols)
    if ncols > 1:
        col_w = min(SEG_WIDTH, (avail - (ncols - 1) * COL_GAP) // ncols)
        if col_w < min_col:
            ncols = 1
            col_w = avail
    else:
        col_w = avail
    if col_w < 12:
        print("\n".join(lefts + [""] * extra_rows))
        return

    if ncols == 1:
        # One column holds `rows` lines; keep the newest after entries that
        # render empty (prompt-only displays) have been dropped.
        cells = cells[-rows:]
    else:
        cells = cells[-(rows * ncols):]
    cols = [column_lines(cells[i * rows:(i + 1) * rows], rows, col_w)
            for i in range(ncols)]
    # Multiple columns sit against the right edge. A single column starts right
    # after the left rows and takes all the remaining width, so a long prompt
    # wraps less and the middle of the pane is not left empty.
    start = width - (col_w * ncols + COL_GAP * (ncols - 1)) if ncols > 1 else max_left + LEFT_GAP

    def styled(cell):
        return STYLE + cell + RESET if cell else ""

    out = []
    for i in range(rows):
        left = lefts[i] if i < len(lefts) else ""
        gap = start - text_width(left)
        if gap < 1:
            out.append(left)
            continue
        parts = [clamp(col[i], col_w) if i < len(col) else "" for col in cols]
        buf = left + " " * gap + styled(parts[0])
        for j in range(1, ncols):
            buf = pad_to(buf, start + j * (col_w + COL_GAP)) + styled(parts[j])
        out.append(buf)
    print("\n".join(out))


def statusline(project):
    lefts = sys.stdin.read().split("\n")
    render_statusline(lefts, project)


def tmux_line(project, count):
    segs = build(collect(project, count))
    print(tmux_escape("    │    ".join(segs)) if segs else "")


FULL_LIMIT = 200


def full_history(project, limit=FULL_LIMIT, session=None, origin=None):
    """Session groups for the project, newest group first.

    Each group is {"session", "start", "rows"}: `start` is the local time of
    the group's earliest prompt in the scanned window, `rows` are
    [text, age, tag] newest first; `tag` is "" or why the bar hides the input
    (cancelled, bash, shell, output, ui, image, paste). With `session` only
    that session is listed; `origin` is the session used to locate the
    project's history directory without filtering. Choice-box questions are
    not cut. The scan is still a backwards pass over history.jsonl, cut at
    `limit` entries."""
    groups, index = [], {}
    for text, age, obj in _cells(collect(project, limit, session, full=True,
                                         origin=origin or session), full=True):
        sid = obj.get("sessionId")
        if not isinstance(sid, str):
            sid = ""
        if sid not in index:
            index[sid] = {"session": sid, "first": None, "rows": []}
            groups.append(index[sid])
        group = index[sid]
        tag = obj.get("hidden")
        group["rows"].append([text, age, tag if isinstance(tag, str) else ""])
        ts = obj.get("timestamp")
        if not valid_timestamp(ts):
            ts = 0
        if ts and (group["first"] is None or ts < group["first"]):
            group["first"] = ts
    for group in groups:
        first = group.pop("first")
        try:
            group["start"] = (time.strftime("%Y-%m-%d %H:%M", time.localtime(first / 1000))
                              if first else "")
        except (OverflowError, OSError, ValueError):
            group["start"] = ""
    return groups


def main():
    argv = sys.argv[1:]
    if argv and argv[0] == "--full":
        rest, session, origin = argv[1:], None, None
        for flag in ("--session", "--origin"):
            if flag in rest:
                at = rest.index(flag)
                val = rest[at + 1] if at + 1 < len(rest) else None
                rest = rest[:at] + rest[at + 2:]
                if flag == "--session":
                    session = val
                else:
                    origin = val
        try:
            limit = int(rest[1]) if len(rest) > 1 else FULL_LIMIT
        except ValueError:
            limit = FULL_LIMIT
        groups = full_history(rest[0] if rest else os.getcwd(), max(1, limit),
                              session, origin)
        print(json.dumps(groups, ensure_ascii=False))
        return
    if argv and argv[0] == "--statusline":
        statusline(argv[1] if len(argv) > 1 else os.getcwd())
        return
    try:
        count = int(argv[1]) if len(argv) > 1 else 2
    except ValueError:
        count = 2
    tmux_line(argv[0] if argv else os.getcwd(), max(1, count))


if __name__ == "__main__":
    main()