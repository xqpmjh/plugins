# CLAUDE.md

A monorepo of independent Claude Code plugins. Each plugin under `plugins/<name>/` has its own `CLAUDE.md` with architecture, invariants and test commands; read it before editing that plugin. Rules here apply to the repository as a whole.

## Layout and conventions

- One plugin per `plugins/<dir>/` directory (the directory name is the plugin name). Reuse suitable helpers within a plugin, but do not share code between plugins; a plugin must work when its directory is copied out alone.
- `.claude-plugin/marketplace.json` at the repository root lists every plugin with `"source": "./plugins/<name>"`. A version number lives in the plugin's `.claude-plugin/plugin.json` and in the marketplace entry; bump both on a re-version, and update the root `README.md` index table when a plugin is added or removed (or when its status text changes).
- When behavior, a command or the repository layout changes, update every doc that states it in the same change (`README.md`, `DEPLOYMENT.md`, the affected `CLAUDE.md`, and that plugin's `README.md`/`SKILL.md`/`SUBMISSION.md`).
- Plugins have no marketplace of their own; only the root `.claude-plugin/marketplace.json` is served. Skill-hub packaging for `prompt-history-bar` (`package-skill.sh`, `SUBMISSION.md`) stays with the plugin.
- Local deployment channels differ per plugin; channel names live in `PLUGIN_CHANNELS` in `scripts/plugin_deploy_lib.py` and per-plugin constraints in `DEPLOYMENT.md`; do not assume every plugin is installed only through the marketplace. When deployment behavior changes, update the matrix, `PLUGIN_CHANNELS`/`inspect_plugin()` in `scripts/plugin_deploy_lib.py`, and its tests together.
- New shared scripts follow the global CLAUDE.md rule: POSIX sh/bash or python3, LF endings protected by `.gitattributes`; one-off local commands on macOS use zsh.
- Validate with `claude plugin validate plugins/<name>` and `claude plugin validate .` (non-strict; a plugin-level `CLAUDE.md` is developer context and triggers a strict-mode warning). Also run `python3 scripts/check-marketplace-sync.py`: it exits 1 when a plugin's `version` or `description` differs from its marketplace entry or when a plugin is missing from the marketplace, and exits 2 when a manifest is unreadable or invalid (including a marketplace entry whose `plugin.json` is missing). Run `python3 -I scripts/test_plugin_deploy.py` after changing `scripts/plugin-deploy.py` or the installer contract/docs it checks, run `python3 -I scripts/test_statusline_protocol.py` after changing either side of the statusline extra-row protocol, and `python3 scripts/plugin-deploy.py status` to check local deployments.
- Runtime verification entry: `.run-plugins/driver.sh` (run it with `--help` for covered checks and exit codes).
- `local/` is git-ignored and holds reference material and stray files that are deliberately not tracked. It does not exist in a fresh clone. Tracked code must not depend on it; documentation may mention it.

## Git

- Commit identity is the GitHub noreply one (`xqpmjh`), never a company identity.
- After a finished change (checks passing, versions bumped, and the code-review/security-review/simplify review channels run before the commit), commit and `git push` to `origin main` without asking: the marketplace installs from GitHub, so an unpushed change cannot be installed. Before pushing, run bare `git ls-remote origin HEAD` with a 15–20 s timeout; if it fails or times out, report that the push channel is unreachable and do not push. Send `git push` as a bare command. Then run `python3 scripts/plugin-deploy.py status`; for installed channels that drifted, give the user the single `python3 scripts/plugin-deploy.py update <plugin ...>` command (or run it only from a session with the user's explicit write exemption for that command, per `DEPLOYMENT.md`; wrap with `myproxy` when the network needs the shell proxy). Do not enumerate per-plugin `/plugin` commands or switch a plugin's deployment channel yourself; `/plugin-ship` calls this same repo script as the release entry.
- Do not create remote repositories or archive other repositories without the user's explicit instruction.
