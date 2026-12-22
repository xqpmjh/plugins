# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

One Claude Code plugin, **agent-delegate** (this directory, `plugins/agent-delegate/` in the `xqpmjh/plugins` monorepo). It delegates self-contained tasks to local external agent CLIs through one headless runner and logs normalized usage. v0.1 has a single adapter, `qoder` (Qoder CLI CN, `qoderclicn`, bundled with QwenWorkCN), using that account's own Credits. Repository-level rules are in the root `CLAUDE.md`.

## Commands

```zsh
zsh tests/run.sh                 # prints "N passed, M failed"; exit 1 on failure
zsh -n scripts/agent-run scripts/adapters/qoder.sh scripts/adapters/_template.sh
claude plugin validate .         # non-strict; the root CLAUDE.md triggers a strict-mode warning
```

`tests/run.sh` drives `scripts/agent-run` against a fake `qoderclicn` stub (created under `mktemp -d` and removed on exit). It never calls the real CLI or spends Credits.

## Architecture

- `scripts/agent-run` — zsh CLI and the only stable entry point. Parses options, sources `scripts/adapters/<agent>.sh`, fills omitted `-m/-r/-P` from the adapter's defaults, resolves `-w` (default `$PWD`), reads the prompt from args or stdin, calls `adapter_run`, and merges the adapter's normalized JSON with run metadata (`ts`, `agent`, `label`, `prompt_preview`, `exit_code`, `ok`). Prints the full record and appends one JSON line to `${AGENT_DELEGATE_STATE_DIR:-plugins/agent-delegate/state}/runs.jsonl` (dir 0700, file 0600); the logged line drops `prompt_preview`, `result` and `error` unless `AGENT_DELEGATE_LOG_CONTENT=1`. Exit 0 when `ok`, 1 when `is_error` or the adapter exits nonzero, 2 on usage errors.
- `scripts/adapters/qoder.sh` — resolves `qoderclicn` (`QODERCLICN_BIN`, then the QwenWorkCN app bundle, then `qoderclicn`/`qodercn` on `PATH`), runs `-p <prompt> -o json -w <cwd> --permission-mode <perm>` plus `-m`, `--reasoning-effort`, `--max-turns`, and maps the CLI's result JSON (`result`, `is_error`, `errors`, `error_code`, `total_credits`, `total_cost_usd`, `modelUsage`, `session_id`, `duration_ms`, ...) into the normalized record. `AD_DRY_RUN=1` prints `{"dry_run":true,"command":[...]}` and does not invoke the CLI.
- `scripts/adapters/_template.sh` — contract for new adapters; excluded from `--list-agents` by the `[!_]*.sh` pattern.
- `skills/delegate/SKILL.md` — auto-triggered delegation contract (when to delegate, self-contained prompt, bare command, verification, budget, concurrency).
- `skills/qoder/SKILL.md` — explicit `/agent-delegate:qoder` wrapper with Qoder defaults and model list.
- `state/runs.jsonl` — runtime ledger (git-ignored via the plugin's `.gitignore`); do not commit.

## Invariants

- **The stable runner path is `~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run`.** `~/.claude/settings.json` exempts `zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *` from the sandbox, and the exemption only matches when the runner is the whole Bash command (no `cd` prefix, pipes, or `;`). The plugin cache path (`~/.claude/plugins/cache/...`) changes with every version, so skills must not depend on `CLAUDE_PLUGIN_ROOT` for the runner.
- **Run `qoderclicn` outside the Bash sandbox.** Inside the sandbox it fails with `Qoder CLI cannot access the saved login store` and gateway egress is blocked; that is why the exemption exists.
- **The prompt is self-contained input, not conversation context.** The delegated agent does not see this session; the skill requires cwd, goal, files, constraints, acceptance criteria and expected output in the prompt.
- **Defaults live in the adapter, overrides in `agent-run`.** `qoder`: model `DeepSeek-Flash`, effort `high`, permission `accept_edits`. `adapter_allowed_permissions` is an allowlist: `qoder` accepts only `accept_edits` and `dont_ask`, and `agent-run` rejects every other `-P` value before calling the adapter (`bypass_permissions` is intentionally refused in v0.1). `qoderclicn --list-models` is authoritative for model names (display names such as `DeepSeek-Flash` map to internal keys such as `dfmodel` in `modelUsage`).
- **Every run writes exactly one normalized JSON line**, whether it succeeds or fails (missing binary, parse failure, error JSON, nonzero exit). The state line is metadata-only by default: `prompt_preview`, `result` and `error` are omitted unless `AGENT_DELEGATE_LOG_CONTENT=1`; the state directory is 0700 and the log file 0600. `usage_source` is `reported` only when the adapter returned a numeric credits value.
- **The adapter does not run the CLI in dry-run**, and `agent-run` does not create `state/` in dry-run.
- **No polling in the runner.** It is synchronous; Claude Code can start it with Bash `run_in_background: true` and wait for the completion notification.
- **No network or real CLI in tests.** Stub only; real smoke tests belong in the README/status evidence, not the suite.
- **v0.1 adapter scope is Qoder only.** Add other agents (Codex, Cursor, Trae, QwenWork CLI) only after verifying a headless call, a JSON result, and a usage field; otherwise leave them out rather than guessing their schemas.
- The prompt is passed to `qoderclicn` via `-p <prompt>` (argv), so very large prompts are bounded by the OS argument limit.

## Docs that restate behaviour

`README.md` and both `SKILL.md` files describe options, defaults, record fields and the sandbox exemption. A behaviour change needs matching edits in the README, the affected SKILL.md, and this file. The version is duplicated in `.claude-plugin/plugin.json` and the repository-root `.claude-plugin/marketplace.json`; bump both, and update the plugin row in the root `README.md`.
