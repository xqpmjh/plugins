# Prompt History Bar

A Claude Code status line that shows the recent prompts for the **current
project** in a right-side column, newest at the bottom, each with an age.

![preview](docs/preview.svg)

The left side is the usual status line information: path, branch (inside a
git checkout), model and effort level on one row (`model[effort]`), and
context budget. The right side answers a different question:
*what was I just working on here?*

With the plugin installed, a small inline `ph-bar [-]` toggle (short for Prompt History Bar) sits
at the end of the mode/hint line under the prompt
(`auto mode on (shift+tab to cycle)`), separated from the hint text by ` · `. Click it to fold the
bar: the status line output is hidden and the label ends with
`ph-bar [+]` instead. The label is drawn in the plugin's `color`
(default `#87afff`, the same as the bar's prompts). Click again to unfold. The fold lasts for the current session;
a new session starts unfolded. In the fullscreen layout Claude Code keeps one
blank row for the configured status line command while folded. The toggle is
drawn by the plugin's mod hooks, so the status-line-script-only install has no
toggle.

## Why

Claude Code remembers prompt history, but it is buried in the input history.
The status line is always visible, so it is a good place for the last few
inputs in this project. The bar is scoped to the project directory, so a
different repository shows a different list. Two sessions in the same
directory share that list unless you install with `--session`.

## Install

### From this repository's marketplace

The `xqpmjh/plugins` repository is its own plugin marketplace, so installing does
not depend on the Claude plugin directory:

```text
/plugin install prompt-history-bar --marketplace xqpmjh/plugins
```

Or add the marketplace once, then install from `/plugin`:

```text
/plugin marketplace add xqpmjh/plugins
/plugin install prompt-history-bar@xqpmjh-plugins
```

Start a new Claude Code session, then run
`/prompt-history-bar:prompt-history-bar --install`. The skill locates its own
installer and asks for confirmation before editing settings.

The same command takes three forms:

| Command | Effect |
|---|---|
| `/prompt-history-bar:prompt-history-bar` | Open the prompt history pane for the current session |
| `/prompt-history-bar:prompt-history-bar --install` | Install the status line, or report that it is already installed |
| `/prompt-history-bar:prompt-history-bar --uninstall` | Remove the status line entry (asks whether to also delete the runtime copy). If a sandbox blocks the settings backup, it prints the command to run in your own terminal |

Uninstalling the plugin from `/plugin` does not remove the status line: it lives
in `settings.json`. Run `--uninstall` first, then remove the plugin.

### As a personal skill

```bash
git clone https://github.com/xqpmjh/plugins.git
mkdir -p ~/.claude/skills
cp -R plugins/plugins/prompt-history-bar/skills/prompt-history-bar ~/.claude/skills/
bash ~/.claude/skills/prompt-history-bar/scripts/install.sh --dry-run
bash ~/.claude/skills/prompt-history-bar/scripts/install.sh
```

`install.sh` is a wrapper around `install.py`; both do the same thing, and the
`.py` one is what to use if a distribution channel does not ship shell scripts.

The installer copies the runtime to `~/.claude/statusline/prompt-history-bar/`
and adds a `statusLine` entry to `~/.claude/settings.json`. It backs up the
settings file, validates the result, and refuses to overwrite a different
`statusLine` unless you pass `--force`.

Start a new Claude Code session afterwards. The status line is skipped until
the workspace trust prompt is accepted.

### Options

| Option | Effect |
|---|---|
| `--lang en\|zh` | Age labels in English (default) or Chinese |
| `--paste` | Show the agent's reply line (or the paste's first line) instead of `[paste]` |
| `--session` | Show only the current session's prompts instead of the whole directory |
| `--refresh N` | Also re-run the status line every N seconds (whole number, minimum 1), so the bar and its age labels update while Claude is busy or idle |
| `--force` | Replace an existing, different `statusLine` command |
| `--dry-run` | Print the change without writing |
| `--uninstall` | Remove the `statusLine` entry |
| `--purge` | With `--uninstall`, also remove the runtime copy |

## Full history: `/prompt-history-bar:prompt-history-bar`

The status line shows the newest few prompts. When the plugin is installed
(`/plugin install`), `/prompt-history-bar:prompt-history-bar` opens a pane with
the current session's prompts (up to 200), newest first.
`/prompt-history-bar:prompt-history-bar full` (or `all`, `--full`) lists every session
of the project instead, in segments under a header with the session's start
time (its earliest prompt among the 200 scanned; the current session is
marked). Wheel or arrow keys scroll the pane; Esc closes it. It runs
`history_bar.py --full <dir> [--session ID] [--origin ID]` from the plugin folder
(the current session id is passed as `--origin` so the project lookup also works
inside a git worktree) and applies
the same noise filters as the bar, with two differences: inputs the bar hides
are listed dimmed under a tag (`[cancelled]` Esc-cancelled prompts, `[bash]`
`!...` inputs, `[shell]` bare commands such as `ls`, `[pasted output]`, `[ui
command]` such as `/model`, `[image only]`, `[paste only]`; keystroke garbage
and exit words stay out), and choice-box questions are shown whole instead of
cut. The command declares `[--install | --uninstall | full | all | --full]` as its argument hint, which the input box draws dim after the name. A pane waits below about 110
columns only when a plugin opens it unasked; the command is always placed.

The command runs in Claude Code, not under the status line's environment, so
set its options in the plugin's config: `lang` (`en` or `zh`, the age
labels), `paste` (the paste preview, like `CLAUDE_HISTORY_PASTE=1`), `color`
(a color name or hex for the prompts and the fold toggle label, default
`#87afff`, the status line's default blue) and `italic` (default on). Rows tagged as hidden from the status
line stay dimmed whatever `color` is. A skill-only install (copied into `~/.claude/skills/`) has no command.

## Git worktrees

Prompt History Bar follows the session's project directory when Claude Code
uses a git worktree:

- **Relocated mid-session (`EnterWorktree`).** Claude Code keeps recording the
  session's prompts in `history.jsonl` under the launch directory while
  `workspace.project_dir`/`current_dir` point at the worktree. The status line
  and the history pane resolve the session's newest history entry, so they keep
  showing the launch project's prompts; the left path and branch show the
  worktree. Choice-box answers, paste previews, and cross-session messages are
  still read from the session transcript.
- **Started inside a worktree.** A session launched directly in a linked
  worktree shows that worktree's own history; when it has no history of its
  own, it falls back to the main worktree root.
- **Linked worktrees only.** Detection reads the worktree's `.git` file and its
  gitdir's `commondir`. A submodule's gitdir has no `commondir` and is not
  treated as a worktree.
- **Without a session id.** `history_bar.py <dir> [count]` (the tmux line) and
  `history_bar.py --full <dir>` have no session id, so a session relocated from
  a subdirectory of the repository into a worktree cannot be mapped back to
  that subdirectory and falls back to the main worktree root. Pass `--origin
  <session id>` to `--full` to resolve the session's launch project; the plugin
  pane adds it automatically.
- **Scan bound.** Resolving the session's project scans at most the last 4 MiB
  of `history.jsonl`; if the session has no entry in that window, the lookup
  falls back to the path candidates.

## Requirements

- Claude Code with status line support. The fold toggle needs the plugin
  install; the status line script alone works without it.
- Python 3.8+ (`python3` on `PATH`).
- macOS or Linux. Windows is not tested.
- tmux is optional but recommended: it gives the exact pane width. Claude Code
  also sets `COLUMNS` for status line commands; the script prefers tmux, then
  `COLUMNS`, then `/dev/tty`, then a cached width, then 120.

The status line input JSON has no terminal width, so width detection is
best-effort. Set `CLAUDE_HISTORY_WIDTH` to pin it.

## Configuration

Set environment variables in the shell that launches Claude Code:

| Variable | Default | Meaning |
|---|---|---|
| `CLAUDE_HISTORY_LANG` | `en` | `en` or `zh` age labels |
| `CLAUDE_HISTORY_PASTE` | off | `1` to show the agent's reply line, or the paste's first line, for pasted text |
| `CLAUDE_HISTORY_CHOICES` | on | `0` to hide choice-box answers (read from the session transcript) |
| `CLAUDE_HISTORY_PEERS` | on | `0` to hide cross-session messages received from another Claude Code session (read from the session transcript) |
| `CLAUDE_HISTORY_CANCELLED` | on | `0` to keep prompts cancelled with Esc before the agent answered (read from the session transcript) |
| `CLAUDE_HISTORY_SCOPE` | directory | `session` to list only the running session's prompts |
| `CLAUDE_HISTORY_WIDTH` | auto | Force a width in terminal cells |
| `CLAUDE_HISTORY_STYLE` | italic blue | ANSI style for history cells |
| `DEBUG` | off | `1` to log width decisions |

If the bar uses the wrong width after a resize, set `CLAUDE_HISTORY_WIDTH` or
restart the session; the last successful width is cached per pane/session.

## Privacy and data access

Everything stays on the machine. There are no network calls and no telemetry.
The status line script registers no hooks. The plugin's mod hooks are the
`/prompt-history-bar:prompt-history-bar` command (see below), which runs the
bundled `history_bar.py` with `python3` when you type it and reads the same
files as the bar, and the fold toggle: `StatusLine` hides the command's output
while folded, and `PromptHint` draws the mode/hint line with a `ph-bar [-]` / `ph-bar [+]`
Button in the same row, separated from the hint text by ` · `, and flips the in-session `folded` flag. The toggle hooks read and write no
files.

Here `<config>` means `$CLAUDE_CONFIG_DIR` when set, otherwise `~/.claude`.

| Read | When | Why |
|---|---|---|
| `<config>/history.jsonl` | every render | the prompts shown in the bar; inside a linked git worktree, the last 4 MiB is also scanned for the session's newest `project` entry |
| `<config>/paste-cache/<hash>.txt` | only with `CLAUDE_HISTORY_PASTE=1` | paste preview |
| `<config>/projects/*/<session>.jsonl` | every render, unless `CLAUDE_HISTORY_CHOICES=0`, `CLAUDE_HISTORY_PEERS=0` and `CLAUDE_HISTORY_CANCELLED=0` are all set; also with `CLAUDE_HISTORY_PASTE=1` | choice-box answers and Esc-cancelled prompts (last 4 MiB scanned), cross-session messages (last 64 MiB scanned); with the paste preview, the agent's first reply line to a paste |
| `<config>/settings.json` | install/uninstall only | register/remove `statusLine` |
| `<worktree>/.git` and its gitdir's `commondir` | every render inside a linked git worktree | map the worktree to the main worktree root for history lookup |
| `git -C <project> rev-parse` | every render | branch name on the left |

`history.jsonl` contains prompt text. The bar displays it; avoid screen-sharing
or recording when it contains sensitive inputs. Paste previews are opt-in for
the same reason.

The status line also writes local state under `${TMPDIR}/claude-history-bar-<uid>/`
(mode 0700): the per-pane width cache and, when `CLAUDE_HISTORY_PEERS` is on, a
cache of cross-session messages (sender names and first lines, keyed by
transcript inode and scanned offset) so an unchanged or extended transcript is
not rescanned from the start on every refresh. Set `CLAUDE_HISTORY_PEERS=0` to
stop reading cross-session messages and writing their cache; delete the state
directory to clear it.

The history file is an internal Claude Code file, not a public API. The reader
degrades gracefully when it is missing or a record cannot be parsed, but its
format can change. Tested against the installed Claude Code on 2026-10-27.

## How it works

`statusline.py` reads Claude Code's JSON from stdin, strips C0/C1 control
characters from its fields, builds up to four left rows (path, branch,
model[effort], context), and calls `history_bar.render_statusline`.
`CLAUDE_STATUSLINE_EXTRA_ROWS=N` adds N history rows with blank left cells so a
wrapping status line command can place its own rows in them; the cross-plugin
protocol with `session-overseer`'s wrapper is documented in the repository's
`DEPLOYMENT.md`. The history reader scans
`history.jsonl` backwards in 64 KiB blocks and stops early when the exact
workspace directory has enough entries; otherwise (for example when entries
come from a parent directory or the realpath leg) it may scan the whole file. The
status line uses the session's launch directory (`workspace.project_dir`) for
history lookup, falling back to `current_dir`, so a `cd` in the session does not
lose the project's history; the left path and branch follow `current_dir`.
Inside a linked git worktree, the lookup also tries the project recorded for
the session's newest `history.jsonl` entry (the last 4 MiB is scanned; Claude
Code keeps writing prompts under the launch directory after `EnterWorktree`
relocates the session), and offers the main worktree root as a parent.
It matches both the logical project path and its realpath, tries parents up to
the git root (four levels at most; none when there is no `.git`), and ignores bash-mode inputs (`!...`), UI commands (`/effort`,
`/model`, ...), exit words, stray inputs of at most two characters with no
letters (`` ` ``, `1`), bare shell commands (`ls`, `git status`), pasted `git status` / `ls -l` output, and inputs that are only image
placeholders (an input that is only a paste is shown as its first line with the
preview on, and skipped otherwise; `[Image #N]` is dropped from entries that also have text, along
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

A message sent to this session from another Claude Code session (a cross-session
message) is not in `history.jsonl` either. The bar reads it from the session
transcript and lists it in time order, marked `⇄`, as `@<sender>: <first line of
the message>`; the last 64 MiB of the transcript is scanned, so a message early
in a long session still shows. A session-scoped bar shows such a message even before the session
has any typed prompts of its own. Subagent hand-backs are not shown. Set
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
right-aligned to the terminal edge; the column
count grows with the pane width. With fewer it uses a single column that
starts right after the left rows
and takes all the remaining width, so the middle of the pane is not left empty.
If the pane is too narrow it falls back to fewer columns, then to one column,
then to the left column alone rather than overflowing. A long prompt wraps onto
the rows the column has to spare (newest first, continuation lines indented),
and is cut with `…` only when those rows run out.

## Troubleshooting

- **No status line at all.** Accept workspace trust. Check `disableAllHooks`
  in settings; it disables the status line too. Managed settings can also
  override `statusLine`.
- **No fold toggle.** The toggle (`ph-bar [-]` / `ph-bar [+]` at the end of the mode/hint
  line under the prompt) is drawn by the plugin's mod hooks on the terminal
  surface; check that the plugin itself (not only the status line script) is
  installed and enabled. Desktop and mobile surfaces do not show it.
- **A blank row remains when folded.** Expected in Claude Code's fullscreen
  layout, which keeps one row for the configured status line command even
  while the hook hides its output.
- **Only the left columns.** The current project has no entries yet, or
  `history.jsonl` is missing. Any prompt in that directory creates entries.
- **Prompts from a parent directory.** Intentional inside a git repository: when
  the exact directory has no entries, parents are tried up to the git root (four
  levels at most). A directory with no `.git` above it matches only itself. A
  linked git worktree also falls back to the main worktree root; a session
  moved into a worktree mid-session is found under its launch directory through
  the session id.
- **`[paste]` instead of text.** Set `CLAUDE_HISTORY_PASTE=1`. The preview is
  the agent's first reply line from the session transcript; a shell
  transcript previews as the command after its prompt. `[paste]` remains only
  when no line has readable text (for example an unreadable cache file) next
  to typed text; a paste-only input like that is skipped.
- **Misaligned right column.** Set `CLAUDE_HISTORY_WIDTH`, or use tmux.

## Uninstall

The installer leaves a self-contained installer in the runtime directory:

```bash
python3 ~/.claude/statusline/prompt-history-bar/install.py --uninstall
python3 ~/.claude/statusline/prompt-history-bar/install.py --uninstall --purge
```

`uninstall.sh` in the same directory does the same thing. Or, if the skill is
still installed:

```bash
python3 ~/.claude/skills/prompt-history-bar/scripts/install.py --uninstall --purge
```

The uninstaller removes only the `statusLine` entry it installed, backs up the
settings file first, and leaves other settings untouched. `--purge` also
removes the runtime copy.

## Development

```bash
bash tests/run-tests.sh
claude plugin test .
claude plugin validate .
```

The tests use a throwaway HOME, require `python3` and `git`, and cover
rendering, language labels, paste privacy, install, reinstall, force
replacement, uninstall, worktrees, and syntax.

To build a package for skill hubs (ModelScope Skills and any hub using the
Agent Skills layout):

```bash
bash package-skill.sh        # dist/prompt-history-bar-<version>.zip
```

The zip puts `SKILL.md` at its root and takes its version from
`.claude-plugin/plugin.json`.

## License

MIT. See [LICENSE](LICENSE).

## 中文快速开始

这个状态栏在右侧显示**当前项目**最近输入的几条 prompt，最新的在最下面，
带相对时间。左侧依次是路径、分支（在 git 仓库内）、同一行的模型与 effort（`模型[effort]`）、上下文预算。

在 Claude Code 里直接装（`xqpmjh/plugins` 仓库自带 marketplace，不需要目录收录）：

```text
/plugin install prompt-history-bar --marketplace xqpmjh/plugins
```

装完开新会话，运行 `/prompt-history-bar:prompt-history-bar --install`，技能会帮你装状态栏；`--uninstall` 卸载状态栏，不带参数打开历史面板。从 `/plugin` 卸载插件不会去掉状态栏，要先运行 `--uninstall`。想手动复制技能：

```bash
git clone https://github.com/xqpmjh/plugins.git
mkdir -p ~/.claude/skills
cp -R plugins/plugins/prompt-history-bar/skills/prompt-history-bar ~/.claude/skills/
bash ~/.claude/skills/prompt-history-bar/scripts/install.sh --dry-run
bash ~/.claude/skills/prompt-history-bar/scripts/install.sh --lang zh
```

`install.sh` 只是 `install.py` 的包装；某些分发渠道不带 `.sh` 文件，这时直接用
`python3 .../scripts/install.py` 一样可以。

安装脚本会先备份 `~/.claude/settings.json`，只改 `statusLine` 一个键。
默认不读粘贴内容；需要显示粘贴首行时加 `--paste`。装完开新会话生效。
不联网、不收集遥测；状态栏脚本本身不加 hook。装成插件后多一个 `/prompt-history-bar:prompt-history-bar` 命令：弹出面板看当前会话的输入历史（最多 200 条），`/prompt-history-bar:prompt-history-bar full` 按会话分段列出整个项目的历史，Esc 关闭（`lang`、`paste`、`color`、`italic` 在插件配置里设）。插件还带一个折叠开关：在模式行（`auto mode on (shift+tab to cycle)`）行尾与提示文字之间用 ` · ` 隔开显示 `ph-bar [-]`，文字颜色用插件的 `color`（默认 `#87afff`，与历史条目的字色一致）；点击后隐藏状态栏输出、文字变为 `ph-bar [+]`，再点恢复；fullscreen 布局下状态栏位置会保留 1 行空白。折叠只对当前会话生效，新会话默认展开。

在 git worktree 里同样可用：会话中途用 `EnterWorktree` 进入 worktree 后，状态栏和面板继续显示会话启动目录的历史，左侧路径和分支跟随 worktree；直接在 worktree 里启动的会话显示该 worktree 自己的历史，没有历史时回退到主 worktree 根。独立的 `history_bar.py <dir>`（tmux 单行用法）和未带 `--origin` 的 `--full <dir>` 没有会话 id，中途从仓库子目录移入 worktree 的会话只能回退到主 worktree 根；插件面板会自动把当前会话 id 作为 `--origin` 传入。