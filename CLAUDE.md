# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

A monorepo of independent Claude Code plugins. Each plugin under `plugins/<name>/` has its own `CLAUDE.md` with architecture, invariants and test commands; read it before editing that plugin. Rules here apply to the repository as a whole.

## Layout and conventions

- One plugin per `plugins/<dir>/` directory (the directory name is the plugin name), with its own `.claude-plugin/plugin.json`, `README.md`, `CLAUDE.md` and tests. Do not share code between plugins; a plugin must work when its directory is copied out alone.
- `.claude-plugin/marketplace.json` at the repository root lists every plugin with `"source": "./plugins/<name>"`. When adding, removing or re-versioning a plugin, update its entry there, its own `plugin.json`, and the index table in the root `README.md`. A version number lives in `plugin.json` and in the marketplace entry; bump both.
- When behavior, a command or the repository layout changes, update every doc that states it in the same change (`README.md`, the affected `CLAUDE.md`, and that plugin's `README.md`/`SKILL.md`/`SUBMISSION.md`).
- Plugins have no marketplace of their own; only the root `.claude-plugin/marketplace.json` is served. Skill-hub packaging for `prompt-history-bar` (`package-skill.sh`, `SUBMISSION.md`) stays with the plugin.
- Validate with `claude plugin validate plugins/<name>` and `claude plugin validate .` (non-strict; a plugin-level `CLAUDE.md` is developer context and triggers a strict-mode warning). Also run `python3 scripts/check-marketplace-sync.py`: it exits 1 when a plugin's `version` or `description` differs from its marketplace entry, or when a plugin is listed on only one side.
- `local/` is git-ignored and holds reference material and stray files that are deliberately not tracked (`local/agent-output-formatter/docs/` research records that quote private instructions and local paths; `local/agent-output-formatter/Karpathy-ASD-STE100/`, about 90 MB of third-party downloads; `local/sensitive-info-guard/research-report.md`; a loose screenshot from prompt-history-bar). It does not exist in a fresh clone. Tracked code must not depend on it; documentation may mention it.
- There are no sub-repositories or subtrees. The former standalone repositories (`prompt-history-bar`, `agent-output-formatter`) were merged in by plain copy.

## Git

- Commit identity is the GitHub noreply one (`xqpmjh`), never a company identity.
- After a finished change (checks passing, versions bumped), commit and `git push` to `origin main` without asking: the marketplace installs from GitHub, so an unpushed change cannot be installed. Send `git push` as a bare command, then give the user the update commands.
- Do not create remote repositories or archive other repositories without the user's explicit instruction.
