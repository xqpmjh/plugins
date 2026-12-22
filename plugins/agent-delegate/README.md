# agent-delegate

Delegate self-contained tasks to local external agent CLIs through one headless runner and a normalized quota ledger. v0.1 ships one adapter, `qoder`: Qoder CLI CN (`qoderclicn`, bundled with the QwenWorkCN desktop app), which spends the Qoder CN account's own Credits.

Status: verified 2026-12-22 inside Claude Code's Bash sandbox through the excluded-command entry below: `DeepSeek-Flash` + reasoning effort `high` read a fixture file and returned its content (fresh session 1.556 Credits); resumed session calls cost 0.046–0.062 `credits_run`. The test suite drives a fake CLI and spends no Credits.

## Skills

- `agent-delegate:delegate` — auto-triggered when a task should be handed to Qoder or another local agent; also callable as `/agent-delegate:delegate`.
- `agent-delegate:qoder` — explicit Qoder delegation: `/agent-delegate:qoder <task>` (defaults: `DeepSeek-Flash`, effort `high`, permission `accept_edits`).

## Prerequisites

- `zsh` and `python3` (standard library only) are required by the runner and adapters.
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

Options: `-a AGENT` (default `qoder`), `-m MODEL`, `-r low|medium|high|xhigh|max`, `-w DIR` (default current directory), `-P accept_edits|dont_ask` (adapter allowlist; anything else is rejected), `-k SESSION_KEY` (reuse a named session), `--new-session` (ignore the stored session id for `-k`), `-t MAX_TURNS`, `-l LABEL`, `--dry-run`, `--list-agents`, `--list-models`, `--` before a prompt that starts with `-`. A prompt can also be piped on stdin.

## Session reuse (`-k`)

Related tasks can share one agent session: pass `-k <name>`. The first run creates a session and records its id in `state/sessions/<agent>/<name>.json` (0600, inside 0700 dirs); later runs pass `--resume <id>` (`-r <id>` for `qoder`). `--new-session` ignores the stored id and starts a fresh session. Session history carries over, so keep one key per workstream and do not mix unrelated tasks.

Measured 2026-12-22 on Qoder CN with `DeepSeek-Flash` + effort `high` (cwd `tests/fixtures`):

| Call | Reported `credits` (session total) | `credits_run` | Wall time |
| :--- | :--- | :--- | :--- |
| fresh session, 2 turns | 1.5558 | 1.5558 | 1.9 s |
| resumed | 1.6182 | 0.0624 | 0.8 s |
| resumed | 1.6637 | 0.0455 | 0.7 s |

Qoder's `total_credits` is cumulative for the session; the adapter labels it `credits_scope: "session"`, and `agent-run` derives `credits_run` as the delta so later calls cost about 1/25–1/34 of a fresh session and finish in about half the wall time.

Each run prints one pretty JSON record to stdout and appends one metadata line to `plugins/agent-delegate/state/runs.jsonl` (git-ignored; directory mode 0700, file 0600). The state line omits `prompt_preview`, `result` and `error` unless `AGENT_DELEGATE_LOG_CONTENT=1` is set. Exit code is 0 when `ok` is true, 1 when `is_error` is true or the adapter exits nonzero, 2 on usage errors.

Printed record fields: `ts`, `agent`, `label`, `model`, `reasoning_effort`, `cwd`, `permission_mode`, `prompt_preview` (first 200 chars), `exit_code`, `ok`, `session_key`, `resumed`, `credits_run`, `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `credits_scope`, `cost_usd`, `usage_source` (`reported` or `unknown`), `models`, `session_id`. The state line keeps every field except `prompt_preview`, `result` and `error`. `credits` is the adapter-reported amount (for `qoder`, the session cumulative total); `credits_run` is this run's incremental cost. Sum `credits_run`, not `credits`.

## Adapters

v0.1 has `qoder` only. Other local agents (Codex, Cursor, Trae) and the QwenWork CLI do not yet have a verified headless call plus usage output, so they are not adapters. `scripts/adapters/_template.sh` is the starting stub: globals `adapter_name`, `adapter_default_model`, `adapter_default_effort`, `adapter_default_permission`, `adapter_allowed_permissions`; required function `adapter_run` (inputs `AD_PROMPT`, `AD_MODEL`, `AD_EFFORT`, `AD_CWD`, `AD_PERM`, `AD_MAX_TURNS`, `AD_DRY_RUN`, `AD_RESUME_SESSION`); optional `adapter_list_models`. `adapter_run` prints one normalized JSON object with keys `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `credits_scope` (`run` or `session`, cumulative), `cost_usd`, `usage_source`, `models`, `session_id`, and exits with the underlying CLI's status. When `AD_DRY_RUN=1` it must not call the CLI and prints `{"dry_run": true, "agent": "<name>", "command": [...]}`. `agent-run` validates the agent name, prompt, cwd, permission mode and session key, calls the adapter, augments metadata (adapter keys cannot override runner metadata), prints the record and logs it.

## Limits

- Credits are logged only when the adapter reports them (`usage_source: "reported"`); adapters without a usage field log `usage_source: "unknown"` and `credits: null`.
- The prompt is passed to `qoderclicn` as an argument (`-p`); extremely large prompts are bounded by the OS argument limit.
- Long tasks can be launched with `run_in_background: true` from Claude Code; the runner itself is synchronous and does not poll.
- `state/` holds local run history (`runs.jsonl`) and named session maps (`sessions/<agent>/<key>.json`), is written 0600 inside 0700 directories, keeps metadata only by default (`AGENT_DELEGATE_LOG_CONTENT=1` opts into storing prompt/result/error text), and is never committed. `AGENT_DELEGATE_STATE_DIR` overrides the `state/` location.
- `--dry-run` exits 1 when the adapter cannot resolve its CLI or prints an error object (no state is written).
- Reusing a session key carries the conversation history into later calls; use a separate key or `--new-session` when the task must not see earlier context.
