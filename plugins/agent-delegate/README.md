# agent-delegate

Delegate self-contained tasks to local external agent CLIs through one headless runner and a normalized quota ledger. v0.1 ships one adapter, `qoder`: Qoder CLI CN (`qoderclicn`, bundled with the QwenWorkCN desktop app), which spends the Qoder CN account's own Credits.

Status: v0.1.1. Verified 2026-12-22 inside Claude Code's Bash sandbox through the excluded-command entry below: `DeepSeek-Flash` + reasoning effort `high` read a fixture file and returned its content; the run was logged with `credits: 1.565`. The test suite drives a fake CLI and spends no Credits.

## Skills

- `agent-delegate:delegate` — auto-triggered when a task should be handed to Qoder or another local agent; also callable as `/agent-delegate:delegate`.
- `agent-delegate:qoder` — explicit Qoder delegation: `/agent-delegate:qoder <task>` (defaults: `DeepSeek-Flash`, effort `high`, permission `accept_edits`).

## Prerequisites

- Qoder CLI CN is installed and logged in: `/Applications/QwenWorkCN.app/Contents/Resources/bin/qoderclicn status` reports the account, and `--list-models` lists models. Set `QODERCLICN_BIN` to point at another `qoderclicn` binary.
- The checkout lives at `~/Codes/xqpmjh/plugins` (the sandbox exemption needs a stable path; the plugin cache path changes with every version).
- In `~/.claude/settings.json`:

  ```json
  "permissions": { "allow": ["Bash(zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *)"] },
  "sandbox": { "excludedCommands": ["zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *"] }
  ```

  The runner command must be the entire Bash command — no `cd` prefix, no pipes, no `;` — or the exemption does not match and `qoderclicn` cannot open its login store inside the sandbox.

## Install

```text
/plugin marketplace add xqpmjh/plugins
/plugin install agent-delegate@xqpmjh-plugins
```

Run the plugin directly from the checkout without installing it:

```bash
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --help
```

## Usage

```bash
# list adapters and their defaults
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --list-agents

# current models for an adapter
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --list-models

# resolve the command without spending Credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --dry-run -w /path/to/cwd -- "task"

# run a task (defaults: DeepSeek-Flash, effort high, accept_edits)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w /path/to/cwd -l my-task -- "task"
```

Options: `-a AGENT` (default `qoder`), `-m MODEL`, `-r low|medium|high|xhigh|max`, `-w DIR` (default current directory), `-P accept_edits|dont_ask` (adapter allowlist; anything else is rejected), `-t MAX_TURNS`, `-l LABEL`, `--dry-run`, `--list-agents`, `--list-models`, `--` before a prompt that starts with `-`. A prompt can also be piped on stdin.

Each run prints one pretty JSON record to stdout and appends one metadata line to `plugins/agent-delegate/state/runs.jsonl` (git-ignored; directory mode 0700, file 0600). The state line omits `prompt_preview`, `result` and `error` unless `AGENT_DELEGATE_LOG_CONTENT=1` is set. Exit code is 0 when `ok` is true, 1 when `is_error` is true or the adapter exits nonzero, 2 on usage errors.

Printed record fields: `ts`, `agent`, `label`, `model`, `reasoning_effort`, `cwd`, `permission_mode`, `prompt_preview` (first 200 chars), `exit_code`, `ok`, `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `cost_usd`, `usage_source` (`reported` or `unknown`), `models`, `session_id`. The state line keeps every field except `prompt_preview`, `result` and `error`.

## Adapters

v0.1 has `qoder` only. Other local agents (Codex, Cursor, Trae) and the QwenWork QwenWork CLI do not yet have a verified headless call plus usage output, so they are not adapters. `scripts/adapters/_template.sh` documents the contract: globals `adapter_name`, `adapter_default_model`, `adapter_default_effort`, `adapter_default_permission`, `adapter_allowed_permissions`; required function `adapter_run` printing one normalized JSON object; optional `adapter_list_models`. `agent-run` validates the prompt/cwd/permission mode, calls the adapter, augments metadata, prints and logs the record.

## Limits

- Credits are logged only when the adapter reports them (`usage_source: "reported"`); adapters without a usage field log `usage_source: "unknown"` and `credits: null`.
- The prompt is passed to `qoderclicn` as an argument (`-p`); extremely large prompts are bounded by the OS argument limit.
- Long tasks can be launched with `run_in_background: true` from Claude Code; the runner itself is synchronous and does not poll.
- `state/` holds local run history, is written 0600 inside a 0700 directory, keeps metadata only by default (`AGENT_DELEGATE_LOG_CONTENT=1` opts into storing prompt/result/error text), and is never committed.
