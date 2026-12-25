# Submission notes

Use this as the source text for the Claude plugin directory submission form.
Replace the repository URL after the public repo exists.

## Where to submit

There are two different things:

- `anthropics/claude-plugins-official` is the curated GitHub marketplace. New
  entries are added by Anthropic. Its README points external submissions to the
  directory form, and the docs say official-marketplace listings go through a
  partner contact. Do not open a PR: non-member PRs are closed automatically.
- The **Claude plugin directory** is the public submission path. It requires a
  paid claude.ai plan (Pro, Max, Team, or Enterprise) and a public GitHub repo.
  Automated validation and a security scan run on each version, plus human
  review for a new listing.

Submit through the directory. An official-marketplace listing is a separate
partner conversation and is not something this form guarantees.

## Without a paid plan

The directory requires a paid claude.ai plan. The `xqpmjh/plugins` repository also
ships a self-hosted marketplace (`.claude-plugin/marketplace.json` at its root), so
no listing is needed:

```text
/plugin install prompt-history-bar --marketplace xqpmjh/plugins
```

Verified 2026-10-28 with a throwaway config, when this plugin was still its own repository (before it moved into `xqpmjh/plugins`; not re-run since): `claude plugin marketplace add`,
`claude plugin install`, and the plugin inventory (1 skill) all succeed from a
local clone. `claude plugin validate . --strict` passed for that standalone repository.

## Steps

1. Make the `xqpmjh/plugins` repository public. The plugin lives in its `plugins/prompt-history-bar/` subdirectory; whether the directory's **Plugin bundle** form accepts a subdirectory instead of a repo root is unverified, so check it before submitting.
2. Connect the GitHub account on claude.ai with push access. The repo may stay
   private during validation and review, but must be public before the listing
   goes live.
3. Run `claude plugin validate plugins/prompt-history-bar` (non-strict; `--strict` fails on the root
   `CLAUDE.md` developer-context warning, see the plugin `CLAUDE.md`) and fix anything it reports.
4. Work through the pre-submission checklist:
   https://claude.com/docs/plugins/pre-submission-checklist
5. Open https://claude.ai/directory/manage, choose **Submit new → Plugin
   bundle**, validate, and submit for review.
6. Record the commit SHA you submitted. The directory tracks a branch/tag and
   rescans each version; it may pin the SHA in its listing.

Requirements: a paid claude.ai plan (Pro, Max, Team, or Enterprise), a public
repo, a README, and a LICENSE file. Review combines automated validation, a
security scan per version, and human review for a new listing.

## Basic fields

- **Name / slug:** `prompt-history-bar`
- **Display name:** Prompt History Bar
- **Category:** productivity
- **License:** MIT
- **Repository:** https://github.com/xqpmjh/plugins
- **Homepage:** https://github.com/xqpmjh/plugins/tree/main/plugins/prompt-history-bar
- **Author:** xqpmjh (https://github.com/xqpmjh)

## Short description

Show recent prompts for the current project in a right-side column of the
Claude Code status line, with a mode-line toggle to fold it. Reads local files
only (prompt history, paste preview, and session transcripts); no network or
telemetry.

## Long description

Prompt History Bar adds a right-side column to the Claude Code status line with
the most recent prompts entered in the current project, newest at the bottom,
each with an age. The left side keeps the path, branch (inside a git checkout),
model, effort, and context information, one item per row. On the terminal the
plugin shows a small inline `prompt history bar [-]` / `prompt history bar [+]` toggle at the end of the mode/hint
line under the prompt, separated from the hint text by ` · ` and drawn in the plugin's `color` (default `#87afff`); clicking it folds the bar, hiding the status line output
until clicked again, and the folded state lasts for the current session (in the
fullscreen layout Claude Code keeps one blank row for the configured status
line command).

It is project-scoped: each repository shows its own recent inputs. If the exact
directory has no entries, it tries parent directories up to four levels. In a
git worktree it finds the session's launch project even after `EnterWorktree`
relocates the session, and falls back to the main worktree root. Bash
commands (`!...`), UI-setting commands (`/effort`, `/model`, ...), and exit
words are filtered out.

The status line reads `<config>/history.jsonl` locally, plus the tail of the
session transcript `<config>/projects/*/<session>.jsonl` for choice-box answers
(`CLAUDE_HISTORY_CHOICES=0`), cross-session messages from another Claude Code
session (`CLAUDE_HISTORY_PEERS=0`, last 64 MiB) and Esc-cancelled prompts
(`CLAUDE_HISTORY_CANCELLED=0`). Paste previews are opt-in and read
`<config>/paste-cache` and the transcript (the agent's reply line); by default a paste is shown as
`[paste]`. The status line script registers no hooks; the plugin's mod hooks
are the `/prompt-history-bar:prompt-history-bar` command and the fold toggle
(`StatusLine` hides the output while folded, `PromptHint` draws the mode line
with the `prompt history bar [-]` / `prompt history bar [+]` Button in the same row, separated from the hint text by ` · `, and flips the in-session flag). There are no network calls, telemetry, MCP servers,
or background processes. Installation writes one `statusLine` key to
`settings.json`, after backing the file up; uninstall removes only that key.

## Security and privacy answers

- **Network access:** none.
- **Hooks:** none in the skill package. The Claude Code plugin adds one slash command, `/prompt-history-bar:prompt-history-bar`, which runs the bundled script on demand, and the fold toggle hooks (`ui.render` for `StatusLine` and `PromptHint`); they draw the mode line with the inline `prompt history bar [-]` / `prompt history bar [+]` toggle, hide the status line output while folded, and read or write no files.
- **Telemetry / analytics:** none.
- **Data read at runtime:** `<config>/history.jsonl` (the prompts displayed; inside a linked git worktree, the last 4 MiB is also scanned for the session's newest `project` entry),
  the tail of the session transcript `<config>/projects/*/<session>.jsonl`
  (choice-box answers, off with `CLAUDE_HISTORY_CHOICES=0`; cross-session
  messages, off with `CLAUDE_HISTORY_PEERS=0`, last 64 MiB; Esc-cancelled
  prompts, off with `CLAUDE_HISTORY_CANCELLED=0`, last 4 MiB; and the agent's reply
  line when `CLAUDE_HISTORY_PASTE=1`), optional `<config>/paste-cache`, and the git
  branch via `git -C <project> rev-parse`; inside a linked git worktree, its
  `.git` file and gitdir's `commondir` to find the main worktree root.
- **Data written:** `<config>/statusline/prompt-history-bar/` (the runtime copy)
  and the `statusLine` entry in `<config>/settings.json`, only when the user runs
  the installer; a timestamped backup of settings is kept. At runtime, a private
  per-user state directory (`${TMPDIR}/claude-history-bar-<uid>/`, mode 0700)
  holds the per-pane width cache and, when `CLAUDE_HISTORY_PEERS` is on, a cache
  of cross-session messages (sender names and first lines, keyed by transcript
  inode and scanned offset; disabled with `CLAUDE_HISTORY_PEERS=0`).
- **Data sent off the machine:** none.
- **Surprising behavior:** none beyond installing the status line; the skill
  asks the user to confirm before editing settings.

## Demo

- Screenshot/GIF: capture a terminal showing the right-side column after a few
  prompts in one project.
- Tested: 2026-10-27 on macOS with the current Claude Code release; tmux and
  non-tmux paths checked.

## Reviewer notes

- `settings_helper.py` performs a minimal text replacement so an existing
  `settings.json` keeps its formatting; the result is parsed and compared
  against the original before writing.
- `install.sh --dry-run` shows the exact command without touching anything.
- `tests/run-tests.sh` uses a throwaway HOME and covers rendering, privacy,
  install, reinstall, force replacement, and uninstall.