# Deployment

This repository ships several Claude Code plugins whose local deployment channels are deliberately different. The repository owns the checks and the sync logic in `scripts/plugin-deploy.py`; skills such as `/plugin-ship` only call that script and route the result.

## One entry point

Run from the repository root (or pass the script path; paths are resolved from the script, not the shell cwd):

```bash
python3 scripts/plugin-deploy.py status
python3 scripts/plugin-deploy.py status --json
python3 scripts/plugin-deploy.py update --dry-run
python3 scripts/plugin-deploy.py update [plugin ...]
```

- `status` is read-only. It reports each plugin's repo version, deployed channel, drift and the next command; it exits 0 when clean and 1 when a channel drifts or a plugin is missing from this file's channel configuration. `--json` is the machine-readable form.
- `update` only updates channels that are already installed. It never installs a plugin, switches channels, or edits settings itself. Settings writes are done by the plugins' own installers, with their backups: `prompt-history-bar`'s installer for the statusline runtime, and `session-overseer`'s `install-statusline` when the statusLine wrapper is installed (including the re-wrap after a wrapped prompt-history-bar reinstall). Use `--dry-run` to preview commands.
- `update` inherits the caller's proxy environment (`all_proxy`, `http_proxy`, `https_proxy` and their uppercase variants); it carries no proxy URL or scheme. In a network that needs the local proxy, wrap the command at the shell, for example `myproxy python3 scripts/plugin-deploy.py update ...`, so the proxy definition stays in the shell setup.
- Claude Code's Bash sandbox cannot write under `~/.claude`. `status` runs as-is; `update` must run from a terminal or a session with an explicit write exemption for the command (for example `python3 scripts/plugin-deploy.py *`, optionally wrapped by `myproxy`). Do not add a broad exemption without the user's decision.
- Official validation, mod tests and prompt audits stay owned by the plugin repo and `/plugin-ship`; this script does not replace `scripts/check-marketplace-sync.py`, which validates repo-internal manifest/marketplace agreement.

## Plugin matrix

| Plugin | Target agent / audience | Local channel(s) | Authoritative source | Update / verify | Constraints |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `prompt-history-bar` | Claude Code TUI users (status line, worktrees, tmux); skill-hub consumers via the Agent Skills package (`package-skill.sh`, `SUBMISSION.md`) | (1) marketplace plugin `prompt-history-bar@xqpmjh-plugins` for the pane/fold mod hooks; (2) statusline runtime copied to `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline/prompt-history-bar/` and `statusLine` in `settings.json`; (3) skill-hub zip built under `dist/` | `plugins/prompt-history-bar/.claude-plugin/plugin.json`; installer `skills/prompt-history-bar/scripts/install.py` | `plugin-deploy.py status`; `update prompt-history-bar` refreshes the plugin and re-runs `install.py` with the flags parsed from the installed `statusLine` (language, paste, session, refresh); verify with `status` after `/reload-plugins` or a new session | Marketplace update alone does **not** refresh the statusline runtime. The installer owns its `settings.json` write and refuses a conflicting `statusLine` without `--force`. Skill-hub packaging is manual (`package-skill.sh`). |
| `sensitive-info-guard` | Claude Code sessions committing or pushing from any repository on the machine; the `/sensitive-info-guard:review` skill | skills-dir symlink `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/sensitive-info-guard` -> repo plugin directory (live checkout, intentionally not a marketplace install); denylist under the Claude configuration data dir unless `SIG_DENYLIST` overrides | `plugins/sensitive-info-guard/.claude-plugin/plugin.json` (loaded from the repo via the symlink) | Code changes take effect on the next session or `/reload-plugins`; `plugin-deploy.py status` checks the symlink target and reports a name collision if a marketplace install is active beside it | Do not replace or shadow this symlink with a marketplace install. `update` refuses to resolve a collision automatically; the symlink target and any marketplace install must be handled as an explicit architecture decision. The marketplace entry exists for other machines/installations. |
| `agent-delegate` | Claude Code users delegating work through local external Agent CLIs: Qoder CN CLI, DSH/QwenWork, Doubao CLI, WorkBuddy via CodeBuddy CLI (each with its own login and quota) | (1) marketplace plugin `agent-delegate@xqpmjh-plugins` for skills and the conversation delegation row; (2) stable runner at `~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run` referenced by skills; (3) `permissions.allow` and `sandbox.excludedCommands` entries in `settings.json` for that runner path; (4) external CLIs and logins per the plugin README | Repo plugin manifest for the plugin shell; the checkout path for the runner and adapters | `plugin-deploy.py status`; `update agent-delegate` updates the marketplace plugin; the runner updates with the repo checkout (the local auto-pull hook may fast-forward it) | The stable runner path is part of the sandbox exemption contract; do not move it into the versioned plugin cache. External CLI installation/login/upgrade stays manual per `plugins/agent-delegate/README.md` (WorkBuddy/CodeBuddy: one CLI process at a time). Missing runner path or settings exemptions are reported as drift/manual; `update` does not rewrite settings. |
| `agent-output-formatter` | Claude Code sessions using the evidence-bound output contract; a parallel `~/.codex/AGENTS.md` document is a separate reference, not deployed by this plugin | Kept, not installed by default. If the user chooses later: marketplace plugin `agent-output-formatter@xqpmjh-plugins` **or** a skills-dir symlink; session state under `~/.claude/aof/` | `plugins/agent-output-formatter/.claude-plugin/plugin.json` | `plugin-deploy.py status` reports it as intentionally not installed; if installed, it checks version drift like other marketplace plugins | The plugin's own CLAUDE.md says not to install or promote it unless the user asks; git commits and pushes still follow the root CLAUDE.md rule. Do not auto-install from `update`. Do not create both channels at once. |
| `session-overseer` | Claude Code sessions watched for stalls, loops, context cliffs, hung compaction and repeated API errors (including subagents) | (1) marketplace plugin `session-overseer@xqpmjh-plugins` for the command hooks and skill; (2) status line wrapper runtime copied to `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline/session-overseer/overseer.py` plus `overseer_lib/`, with the previous `statusLine.command` stored as the delegate in `<config>/session-overseer/statusline.json` | `plugins/session-overseer/.claude-plugin/plugin.json`; installer `scripts/overseer.py install-statusline` | `plugin-deploy.py status`; `update session-overseer` refreshes the marketplace plugin and re-copies a drifted wrapper runtime (entry and package); wrapper install is opt-in (`install-statusline`) | The wrapper owns the `statusLine` key while installed; `statusline_args()` unwraps the delegate so prompt-history-bar's channel stays visible, `update prompt-history-bar` forces a prompt-history-bar reinstall then re-wraps, and the wrapper reserves one extra history row through `CLAUDE_STATUSLINE_EXTRA_ROWS=1`. `install-statusline` copies runtime files atomically into a 0700 runtime tree, backs up `settings.json` without following symlinks, and refuses if any other key would change. Without the wrapper, silent timeouts need `overseer.py check` from an OS scheduler. |

All plugins use the repository root `.claude-plugin/marketplace.json` as their single marketplace listing. The root `scripts/check-marketplace-sync.py` keeps `plugin.json` versions/descriptions in sync with that listing.

## Statusline extra-row protocol

`session-overseer`'s statusline wrapper and `prompt-history-bar` coordinate through this contract; neither plugin imports the other:

1. When its own row is shown, the wrapper sets `CLAUDE_STATUSLINE_EXTRA_ROWS=1` in the delegate's environment.
2. The delegate appends the requested number of blank-left rows below its left rows. When history exists, each row is leading spaces followed by the right-side columns; with no history, the reserved rows are empty lines.
3. The wrapper merges its watchdog row into the last reserved row's left side and pads to the row's leading-space width, truncating in display cells to that width minus one separating cell so right-side columns stay aligned. If the delegate output has no room-preserving last row, or history columns leave fewer than two leading-space cells, the wrapper appends its own row instead.
4. A failing delegate never suppresses the watchdog row.

`scripts/test_statusline_protocol.py` runs the wrapper against the real `prompt-history-bar` statusline and asserts row count, merge position and column alignment. Keep both sides in step with that test.

## Adding or removing a plugin

1. Add the plugin directory and its `.claude-plugin/plugin.json`.
2. Add the marketplace entry and update the root `README.md` index.
3. Add its channels and checks to `PLUGIN_CHANNELS` and `inspect_plugin()` in `scripts/plugin_deploy_lib.py`, and add its row to the matrix above. `plugin-deploy.py status` exits 1 when the marketplace and channel configuration disagree.
4. If the plugin has its own installer or external touchpoints, document them in its README/CLAUDE.md and link them from this matrix; do not put plugin-specific details in `/plugin-ship`.

## Local environment notes

- `CLAUDE_CONFIG_DIR` overrides the Claude configuration root; the script reads the installed plugin registry, settings, skills-dir entries, marketplace clone and statusline runtime from there.
- `.claude/settings.local.json` (git-ignored) may contain session-local hooks or permissions, such as the local auto-pull hook. A fresh clone does not have it; tracked code must not depend on it.
- The local auto-pull hook only fast-forwards the repository checkout. Deployed marketplace plugins and the statusline runtime still follow the channels above, which is why `plugin-deploy.py status` checks them separately.
- `/plugin-ship` is the agreed release entry for this repository. It runs the repo's official checks and, for deployment handoff, calls `plugin-deploy.py status`; when the push confirmation includes local channel sync it runs the single `plugin-deploy.py update ...` command, otherwise it gives that command as a pending item, instead of listing per-plugin `/plugin` commands or installer invocations itself.
