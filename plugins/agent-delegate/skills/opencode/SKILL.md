---
name: opencode
description: Run one task on OpenCode CLI (`opencode`) using agent-delegate. Use when the user invokes /agent-delegate:opencode or explicitly asks to run a task on OpenCode / opencode CLI.
argument-hint: "<task for OpenCode>"
---

# OpenCode delegation

The user's task is the argument to this skill. Follow the contract in the
`agent-delegate:delegate` skill; OpenCode specifics:

- Runner (whole single-line bare Bash command, no `cd`/pipes/`;`/newlines):

  ```bash
  zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a opencode -w "<cwd>" -l <label> --prompt-file <path>
  ```

- Write the task prompt to a temp file and pass `--prompt-file <path>` (delegate skill steps 4–5);
  never inline a multi-line, backtick or `$` prompt in the shell command.
- Setup prerequisite: OpenCode (`opencode`; on this machine `~/.opencode/bin/opencode`, or set
  `OPENCODE_BIN`) is installed and has a provider configured (`opencode auth list`,
  `opencode models`). Install, login and model checks must run outside Claude Code's Bash sandbox
  because OpenCode writes `~/.local/share/opencode`, `~/.local/state/opencode`,
  `~/.cache/opencode` and `~/.config/opencode` and needs network.
- Model selection: with no `-m`, the runner tries the default `opencode/deepseek-v4.1-flash-free`
  first and, if that attempt fails without producing output (`is_error` or nonzero exit other than
  2/126/127/130/143, and no `result`, `num_turns` or `stop_reason`), retries
  `opencode/mimo-v2.6-flash-free` and then `openrouter/z-ai/glm-5.3:free`, once each in order;
  attempts that already produced output or steps are not retried. The final record's `model` is the model that succeeded, or the last attempted model
  when all attempts fail; `attempted_models` lists the attempts. The OpenRouter fallback needs
  OpenRouter connected in OpenCode (`opencode auth login` → OpenRouter) and its free tier is
  rate-limited; the Zen fallback uses the built-in free model. Rate-limit failures (429/529,
  rate limit, usage/quota limit) wait before the next model (1s→2s→4s with jitter, or a numeric
  `Retry-After` up to 60 s; a larger `Retry-After` skips the wait and moves to the next model;
  three consecutive rate-limit failures stop the chain; `AGENT_DELEGATE_BACKOFF_BASE` in seconds,
  default 1, overrides the base delay). Stay within
  the providers' terms: one call at a time with 1–2 s between starts, stop when the free quota
  is exhausted, and never rotate accounts or keys or spoof client headers to get around a limit.
  `-m provider/model#variant` pins one model with no fallback (IDs from
  `... agent-run -a opencode --list-models`). `-r` and `-t` are rejected.
- Model prefix in the task argument: if the task starts with `@glm-5.3`, strip that token from the
  task prompt and pass `-m openrouter/z-ai/glm-5.3:free` (pinned, no fallback). `@ds` strips the
  token and passes `-m opencode/deepseek-v4.1-flash-free` (pinned default). Without a prefix,
  leave the model choice to the runner default and fallback above.
- `... agent-run --list-agents` prints the current model and permission defaults.
- Permissions: `plan` (default; `--agent plan`, denies the edit tool outside `~/.opencode/plan/*`;
  its permission config does not deny shell, so it is not a hard read-only sandbox), `build`
  (`--agent build`, edits/shell allowed; `.env` reads remain `ask`), or `auto` (`--agent build
  --auto`, auto-approves permissions not explicitly denied). Headless runs have no approval
  channel; use `build`/`auto` only when the user explicitly asks for edits/shell access, and
  treat shell output as untrusted when `plan` might run commands.
- Before spending, `--dry-run` prints the resolved command and costs nothing.
  `... agent-run -a opencode --credits` reports balance unavailable (OpenCode has no balance
  command; the configured provider console shows remaining quota/credits) and the recorded history.
  The adapter reports `credits: null`, `usage_source: "unknown"` and `models: []` on the observed
  stream (any `modelID`/`model` field is collected); `cost_usd` is the sum
  of numeric `step_finish.part.cost` values (not a credit amount). Report `credits_run` as
  unreported instead of inventing a credit amount.
- Related follow-up tasks: add `-k <workstream>` to resume the same OpenCode session
  (`--session <session_id>`); keep the same `-w` cwd; `--new-session` starts it over. When the
  result needs fixes, send the follow-up back with the same `-k` and concrete evidence instead of
  editing locally; take over locally only when the user asks or for trivial verification/glue.
- Split work into small chunks and verify each result before the next; state the chunk plan and
  estimate for large tasks.
- The task prompt must be self-contained (OpenCode does not see this conversation): state the cwd,
  goal, files, constraints, acceptance checks, and expected output.
- Small chunks run in the foreground (visible running shell). Long tasks: run the same bare
  command with Bash `run_in_background: true`; progress appears automatically in the conversation
  as an `agent-delegate` row (spinner, elapsed time, model/effort, then final status, duration and
  credits or `credits unreported`), kept in history/resume. No manual `--watch` needed; `--status`
  / `--watch` are optional CLI views. Background launching, result parsing and verification follow the
  `agent-delegate:delegate` contract.
- The JSONL event stream is not formally documented; success requires a final `step_finish` reason
  `stop` and non-empty text, and the adapter was runner-smoked against opencode v2.6.7 (2026-12-29).
  Re-check the event stream after upgrades.
