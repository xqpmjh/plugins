---
name: prompt-history-bar
description: Install, configure, or troubleshoot a Claude Code status line that shows recent prompts for the current project in a right-side column. Use when the user asks about prompt history in the status bar, a history sidebar, recent inputs shown in the status line, or wants to install, customize, or share this statusline setup.
argument-hint: "[--install | --uninstall | full | all | --full]"
---

# Prompt History Bar

## Arguments

When run as `/prompt-history-bar:prompt-history-bar`:

- No argument, or `full` / `all` / `--full`: the plugin opens the history pane before this skill
  loads, so this skill is not reached. The pane runs
  `history_bar.py --full <dir> [--session ID] [--origin ID]`; the current
  session id is always passed as `--origin` so the project lookup also works
  inside a git worktree.
- `--install`: install or check the status line. First look for a `statusLine`
  entry in `<config>/settings.json` (`<config>` is `$CLAUDE_CONFIG_DIR` when
  set, otherwise `~/.claude`) that points at
  `statusline/prompt-history-bar/`. If it is there, report that it is installed
  and run `install.py --dry-run` with the same options that produced the
  existing `statusLine` entry (including `--refresh` when `refreshInterval` is
  set), so the result shows whether anything would change. If not,
  follow "Install" below, including its ask-first rule.
- `--uninstall`: remove the status line. Typing the flag is the request, so run
  `python3 ${CLAUDE_PLUGIN_ROOT}/skills/prompt-history-bar/scripts/install.py --uninstall` from the plugin without a second confirmation, then
  report the result and the settings backup path. Ask once whether to add
  `--purge` (also deletes the runtime copy). If the command fails (a sandbox
  can refuse the settings backup under `<config>/`), say what failed and that
  nothing was changed, then give the user this command in a code block to run
  in their own terminal:
  `python3 "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline/prompt-history-bar/install.py" --uninstall`.
  Do not retry another way around the restriction.
- Anything else, apart from the install options listed under "Install" (for
  example `--install --lang zh`): say what the accepted arguments are.

Adds a right-side column to the Claude Code status line: the most recent prompts
entered in the current project, newest at the bottom, each with an age. The left
side keeps the path, branch (inside a git checkout), model and effort on one
row (`model[effort]`), and context information.

Data comes from `<config>/history.jsonl`, which Claude Code writes locally. The
status line script makes no network requests and registers no hooks. When
installed as a plugin, the mod hooks are the
`/prompt-history-bar:prompt-history-bar` command and the fold toggle
(`StatusLine`, `PromptHint`). The command with no argument
opens a pane with the current session's prompts (newest first, up to 200; Esc
closes), and `/prompt-history-bar:prompt-history-bar full` lists the project's
history from the newest 200 entries, in segments headed by each session's start
time (its earliest prompt in that window); it runs the bundled script on demand.
Unlike the bar, it also lists (dimmed, tagged) inputs the bar hides, such
as Esc-cancelled prompts, `!` bash inputs and `/model`-style commands. On the
terminal the fold toggle draws the mode/hint line under the prompt with a
`ph-bar [-]` Button at its end, separated from the hint text by ` · `, in the plugin's `color` (default `#87afff`); clicking it hides the status line output and shows
`ph-bar [+]` instead, and clicking again unfolds. In the fullscreen layout Claude Code keeps
one blank row for the configured status line command while folded. The fold is
per session and starts unfolded; the toggle hooks read and write no files.

## Install

The plugin is installed under Claude Code's plugin directory, or as a personal
skill under `~/.claude/skills/prompt-history-bar/`. In both cases, run the
installer from the skill directory:

```bash
# Personal skill
python3 ~/.claude/skills/prompt-history-bar/scripts/install.py

# Plugin (the variable is expanded in skill content)
python3 ${CLAUDE_PLUGIN_ROOT}/skills/prompt-history-bar/scripts/install.py
```

`install.py` is the installer. `install.sh` and `uninstall.sh` are thin wrappers
that call it, kept for compatibility; some install channels drop shell scripts,
so prefer the `.py` paths when both exist.

The installer copies the runtime to `<config>/statusline/prompt-history-bar/`
and adds or replaces the `statusLine` key in `<config>/settings.json`.

**Ask the user before running it.** This edits their global settings. Show them
the exact command first with `--dry-run`:

```bash
python3 .../install.py --dry-run --lang en
```

Then run it after they agree.

Options:

| Option | Effect |
|---|---|
| `--lang en\|zh` | Age labels in English (default) or Chinese |
| `--paste` | Show the agent's reply line (or the paste's first line) instead of `[paste]` |
| `--session` | Show only the current session's prompts instead of the whole directory |
| `--refresh N` | Also re-run the status line every N seconds (whole number, minimum 1), so the bar and its age labels update while Claude is busy or idle |
| `--force` | Replace a different existing `statusLine` command (backup kept) |
| `--dry-run` | Print the change; write nothing |
| `--uninstall` | Remove the `statusLine` entry |
| `--purge` | With `--uninstall`, also delete the runtime copy |

Without `--force`, the installer refuses to overwrite an existing `statusLine`
that points somewhere else. A write to an existing `settings.json` is backed
up as `settings.json.bak.YYYYMMDD-HHMMSS`, and the new contents are validated
before the file is replaced. A first install that creates the file has nothing
to back up.

Re-running the installer with different `--lang`, `--paste` or `--session`
flags builds a different `statusLine` command, which the helper treats as a
conflict and refuses without `--force`. `--refresh` changes only
`refreshInterval`, so a new value is applied on re-run without `--force`
(omitting it clears it).
To refresh the runtime files only, repeat the flags from the original install
(for example `--lang zh --paste`). To change the command flags deliberately,
pass the new flags together with `--force`; the settings file is backed up
first.

A first install (which adds the `statusLine` key) takes effect in a new Claude
Code session or after reloading settings; refreshing the runtime files with the
same `statusLine` command is picked up on the next refresh. The status line is
skipped until the workspace trust prompt is accepted.

## Configuration

Set these in the environment that launches Claude Code (for example
`~/.zshrc`):

| Variable | Meaning |
|---|---|
| `CLAUDE_HISTORY_LANG` | `en` (default) or `zh` |
| `CLAUDE_HISTORY_PASTE` | `1` to show the agent's reply line, or the paste's first line |
| `CLAUDE_HISTORY_CHOICES` | `0` to hide choice-box answers (default: shown) |
| `CLAUDE_HISTORY_PEERS` | `0` to hide cross-session messages from another Claude Code session (default: shown) |
| `CLAUDE_HISTORY_CANCELLED` | `0` to keep prompts cancelled with Esc before the agent answered (default: hidden) |
| `CLAUDE_HISTORY_SCOPE` | `session` to list only the running session's prompts (default: whole directory) |
| `CLAUDE_HISTORY_WIDTH` | Force a terminal width in cells |
| `CLAUDE_HISTORY_STYLE` | ANSI style for the history cells |
| `DEBUG` | `1` to log width decisions under the state directory |

The status line input JSON does not include terminal dimensions. Width comes
from `CLAUDE_HISTORY_WIDTH` when set; otherwise from tmux when running inside it
(`TMUX_PANE` selects the pane, otherwise the current client), then from
`COLUMNS` (which Claude Code sets for status line commands), then `/dev/tty`,
then the last cached successful value, then 120. tmux gives the most reliable
automatic width; set `CLAUDE_HISTORY_WIDTH` to override it or when running
elsewhere.

## Troubleshooting

- **Nothing appears.** Accept the workspace trust prompt. Check
  `disableAllHooks: true` in settings (it disables the status line too), and
  check that managed settings are not overriding `statusLine`.
- **No fold toggle.** The toggle (`ph-bar [-]` / `ph-bar [+]` at the end of the mode/hint
  line under the prompt) is drawn by the plugin's mod hooks on the terminal
  surface; check that the plugin itself (not only the status line script) is
  installed and enabled. Desktop and mobile surfaces do not show it.
- **A blank row remains when folded.** Expected in Claude Code's fullscreen
  layout, which keeps one row for the configured status line command even
  while the hook hides its output.
- **Only the left column appears.** The current project has no entries in
  `history.jsonl` after filtering, the file is missing, or the pane is too narrow
  for a history column (see "How it works"). Entering a prompt creates entries.
- **The right column is misaligned.** Width detection failed. Set
  `CLAUDE_HISTORY_WIDTH`, or run Claude Code inside tmux.
- **Prompts from a parent directory appear.** That is intentional inside a git
  repository: if the exact directory has no entries, parents are tried up to the
  git root (four levels at most). If no `.git` is found within those four
  levels, only the exact directory is matched. A linked git worktree also falls
  back to the main worktree root; a session moved into a worktree mid-session
  is found under its launch directory through the session id.
- **Pasted text shows `[paste]`.** Enable the preview with
  `CLAUDE_HISTORY_PASTE=1`. An input that is only a paste is listed only when
  the preview has a line to show; with the preview off, or when no line has
  readable text, it is skipped. The preview is the agent's first reply line from
  the session transcript; before the reply, or without a transcript, it is the
  first line of the pasted content (a leading shell prompt is stripped).
  `[paste]` appears only next to typed text.
- **Uninstall.** Run
  `python3 "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline/prompt-history-bar/install.py" --uninstall [--purge]`,
  or `python3 scripts/install.py --uninstall --purge` from the skill directory. The
  `scripts/uninstall.sh` wrapper in the skill directory, or `uninstall.sh` in the
  runtime directory, does the same thing.

## Privacy

The script reads only local files:

- `<config>/history.jsonl` — the prompt history it displays; inside a linked
  git worktree the last 4 MiB is also scanned for the session's newest
  `project` entry.
- `<config>/projects/*/<session>.jsonl` (the session transcript) — choice-box
  answers, cross-session messages and Esc-cancelled prompts on every render
  unless `CLAUDE_HISTORY_CHOICES=0`, `CLAUDE_HISTORY_PEERS=0` and
  `CLAUDE_HISTORY_CANCELLED=0` are all set, and the agent's reply
  line when `CLAUDE_HISTORY_PASTE=1`.
- `<config>/paste-cache/<hash>.txt` — only when `CLAUDE_HISTORY_PASTE=1`.
- A linked worktree's `.git` file and its gitdir's `commondir` — to map the
  worktree to the main worktree root for history lookup.
- Git branch via `git -C <project> rev-parse` for the left column.

The status line writes local state under `${TMPDIR}/claude-history-bar-<uid>/`
(mode 0700): the per-pane width cache and, when `CLAUDE_HISTORY_PEERS` is on, a
cache of cross-session messages (sender names and first lines, keyed by
transcript inode and scanned offset) so unchanged or extended transcripts are
not rescanned from the start. Set `CLAUDE_HISTORY_PEERS=0` to stop reading
cross-session messages and writing their cache; delete the directory to clear it.

Nothing is uploaded. The fold toggle hooks read and write no files; the folded
flag lives in the current session only. The history column displays prompt
text on screen, so be careful when screen-sharing or recording.

## How it works

`statusline.py` reads Claude Code's JSON from stdin, strips C0/C1 control
characters from its fields, builds up to four left rows (path, branch,
model[effort], context), and calls `history_bar.render_statusline`.
`CLAUDE_STATUSLINE_EXTRA_ROWS=N` adds N history rows with blank left cells so a
wrapping status line command can place its own rows in them. The history reader scans
`history.jsonl` backwards in 64 KiB blocks and stops early only when the exact
workspace directory has enough entries; otherwise (for example when entries
come from a parent directory or the realpath leg) it scans the whole file.
The status line uses the session's launch directory (`workspace.project_dir`)
for history lookup, falling back to `current_dir`, so a `cd` in the session does
not lose the project's history; the left path and branch follow `current_dir`.
Inside a linked git worktree, the lookup also tries the project recorded for
the session's newest `history.jsonl` entry (the last 4 MiB is scanned; Claude
Code keeps writing prompts under the launch directory after `EnterWorktree`
relocates the session), and offers the main worktree root as a parent.
It accepts both the logical project path and its realpath, tries parents up to
the git root (four levels at most; none when no `.git` is found within those four levels), and ignores bash-mode inputs (`!...`), UI commands (`/effort`,
`/model`, ...), exit words, stray inputs of at most two characters with no
letters (`` ` ``, `1`), bare shell commands (`ls`, `git status`), pasted `git status` / `ls -l` output, and inputs that are only image
placeholders (an input that is only a paste is shown with the preview on, and
skipped otherwise; `[Image #N]` is dropped from entries that also have text, along
with the separators and invisible characters left at the front, such as the `，`
in `[Image #1] ，说明`).
An input that immediately repeats the previous one in the same project (for
example a resend after a dropped connection) shows once, at its newest time;
the same text with different pasted content stays separate.

A transcript stored inline, without a `[Pasted text ...]` placeholder, keeps
its command; a leading host, bracket, PowerShell, or glyph prompt is stripped
before display. A bare `$`/`%` line is left alone so ordinary text keeps its
subject.

With the paste preview on, a paste is shown as the first line of the agent's
reply to it, read from the session transcript (`<config>/projects/*/<session>.jsonl`)
and paired with the prompt by time; Markdown markers are removed. Until the agent
has written text, or when the transcript is missing, the preview is the first line
of the pasted content.

Answers picked in a choice box (`AskUserQuestion`) are not typed prompts and are
absent from `history.jsonl`. The bar reads them from the session transcript's
`toolUseResult.answers` and lists them in time order, marked `↳`, as
`question → answer` (the question is cut to 16 cells so the answer stays
visible, and a trailing "(Recommended)" tag is dropped); several questions in
one box are joined with ` / `. A rejected box has no answer and is not shown.
Set `CLAUDE_HISTORY_CHOICES=0` to turn this off.

A cross-session message (sent to this session from another Claude Code session)
is also absent from `history.jsonl` and is read from the session transcript. It
is listed in time order, marked `⇄`, as `@<sender>: <first line of the
message>`; the last 64 MiB of the transcript is scanned. A session-scoped bar
shows it even before the session has typed
prompts of its own. Subagent hand-backs are not shown. Set
`CLAUDE_HISTORY_PEERS=0` to turn this off.

A prompt cancelled with Esc before the agent wrote any text or called a tool
is not shown either: the transcript records an `[Request interrupted by user]`
turn right after it and no agent work in between. An interrupt after the agent
has started (a reply or a tool call), or a rejected tool call, keeps the
prompt, since the question was real. Set `CLAUDE_HISTORY_CANCELLED=0` to keep
cancelled prompts. Only the newest three sessions in the list are checked, and
the last 4 MiB of each transcript (64 MiB for cross-session messages).

When the pasted content is the preview, and its first line
looks like a shell prompt (`[user@host dir]$ ...`, `user@host ~ % ...`,
`(base) user@host:~$ ...`, `PS C:\> ...`, or a Starship module line such as
`~/proj on  main ❯ ...`), the prompt says nothing about intent, so it is
stripped and the command after it is shown. A line that is only a prompt is
skipped in favour of the next non-empty line. Bare `#` and `>` are not prompt
signals, so script comments and quoted lines still preview.

With enough entries the history uses up to five columns (each 36–60 cells;
the minimum is about a sixth of the pane width, clamped to 36–52; gap 6),
aligned to the terminal edge; the column count grows with the pane
width. With fewer it is a single column that starts right after the left rows
and takes the remaining width. A long prompt wraps onto spare rows of its column (newest first)
and is cut with `…` only when the rows run out. If the pane is too narrow it
falls back to fewer columns, then to one column, then to the left column alone
rather than overflowing.
