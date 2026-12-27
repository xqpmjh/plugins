# agent-delegate

Delegate self-contained tasks to local external agent CLIs through one headless runner and a normalized quota ledger. Adapters:

- `qoder` — Qoder CLI CN (`qoderclicn`, bundled with the QwenWorkCN desktop app), which spends the Qoder CN account's own Credits.
- `dsh` — DeepSeek Harness headless mode (`dsh --profile headless`) with the vendored MIT copy of QwenWork Connect, which spends the 千问办公 (QwenWork) account's credits.
- `doubao` — official Doubao CLI (`doubao`, `@bytedance/doubao-cli`) in headless `-p` mode, which spends the logged-in Doubao account's quota; defaults to DeepSeek V4.1 Flash (`person-deepseek-v4-1-flash-261017`), effort `high`.

Status: Qoder was verified 2026-12-22 inside Claude Code's Bash sandbox through the excluded-command entry below: `DeepSeek-Flash` + reasoning effort `high` read a fixture file and returned its content (fresh session 1.556 Credits); resumed session calls cost 0.046–0.062 `credits_run`. DSH/QwenWork was verified 2026-12-25 outside the sandbox: `--list-models` returned 16 models for the logged-in account including `qwenwork/deepseek-flash`, a direct `dsh --profile headless --json` run returned `final` with `reason.kind: "completed"` and text `pong`, and `agent-run -a dsh` returned `ok: true`, `result: "pong"`, `credits: null`, `usage_source: "unknown"`. Doubao was verified 2026-12-26 through the runner: `agent-run -a doubao --list-models` listed 21 models for the logged-in account (default `person-deepseek-v4-1-flash-261017` / DeepSeek V4.1 Flash); a default `ask_risky` run returned `ok: true`, `result: "pong"`, a `session_id`, `duration_ms: 31460`, `credits: null`, `usage_source: "unknown"`; an explicit `-P always_allow -m person-deepseek-v4-1-flash-261017 -r high` run returned `ok: true`, `duration_ms: 17086`; and resuming the `-k smoke` session returned `resumed: true` with the same `session_id` in `duration_ms: 8250`. Only no-tool text tasks were exercised; `ask_risky` behavior when an action requires approval has not been tested. The test suite drives fake CLI stubs and spends no Credits. Runner controls added 2026-12-27 (`--prompt-file`, heartbeat / `--status` / `--watch`, `--credits`, `-a auto`) are covered by the stub suite; the live QwenWork balance query in `scripts/qwenwork-balance.mjs` was exercised through the exempt stable runner on 2026-12-27 and returned `available: true`, remaining 84.1565 credits (`个人免费版`), while qoder/doubao returned balance-unavailable hints. The conversation progress row (0.4.0 plugin mod hook) is covered by `claude plugin test .` for row append/state/timer behaviour; its visual drawing should be confirmed in a live session.

## Skills

- `agent-delegate:delegate` — auto-triggered when a task should be handed to Qoder, DSH/QwenWork, Doubao or another local agent; also callable as `/agent-delegate:delegate`.
- `agent-delegate:qoder` — explicit Qoder delegation: `/agent-delegate:qoder <task>` (defaults: `DeepSeek-Flash`, effort `high`, permission `accept_edits`).
- `agent-delegate:qwenwork` — explicit 千问办公 delegation through DSH headless: `/agent-delegate:qwenwork <task>`.
- `agent-delegate:doubao` — explicit 豆包工作 delegation through the official Doubao CLI: `/agent-delegate:doubao <task>`.

## Prerequisites

- `zsh` and `python3` (standard library only) are required by the runner and adapters.
- Qoder CLI CN is installed and logged in: `/Applications/QwenWorkCN.app/Contents/Resources/bin/qoderclicn status` reports the account, and `--list-models` lists models. Set `QODERCLICN_BIN` to point at another `qoderclicn` binary.
- For `dsh`: DeepSeek Harness `dsh` matching the vendored connector (`^0.3.0-rc.1` or `^0.4.0-alpha.1`), Node.js `>=24.22.3`, and `pnpm` on `PATH` for `dsh plugin`. Set `DSH_BIN` to point at another `dsh` binary. If `dsh` itself is installed with pnpm, keep optional dependencies enabled and use `--node-linker=hoisted` (step 1): the headless loader needs the platform package `node-addon-require-builtin-<platform>`, and the isolated linker also leaves `@deepseek-ai/dsh-web`'s undeclared `zod` import unresolved.
- For `doubao`: the official Doubao CLI (`@bytedance/doubao-cli`, Node.js `>=18`, macOS ARM64 / Windows x64 / Linux x64 or ARM64) installed and logged in. Set `DOUBAO_BIN` to point at another `doubao` binary or wrapper.
- The checkout lives at `~/Codes/xqpmjh/plugins` (the sandbox exemption needs a stable path; the plugin cache path changes with every version).
- In `~/.claude/settings.json`:

  ```json
  "permissions": { "allow": ["Bash(zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *)"] },
  "sandbox": { "excludedCommands": ["zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *"] }
  ```

  The runner command must be the entire Bash command and a single line — no `cd` prefix, no pipes, no `;`, no embedded newlines — or the exemption does not match and the selected CLI cannot access its login store or `~/.dsh` state inside the sandbox.

## Install

```text
/plugin marketplace add xqpmjh/plugins
/plugin install agent-delegate@xqpmjh-plugins
```

Run the plugin directly from the checkout without installing it:

```bash
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --help
```

## QwenWork via DSH

The connector is vendored at `plugins/agent-delegate/vendor/dsh-qwenwork-connect/` (MIT; source, tag and local changes in `UPSTREAM.md`). Nothing is installed from the `dsh-qwenwork-connect` npm package. Run these steps in your own terminal, outside Claude Code's Bash sandbox, because DSH initializes and writes `~/.dsh`:

1. Install or upgrade DSH to a release accepted by the vendored connector:

   ```bash
   npm install -g @deepseek-ai/dsh@latest
   # or, with pnpm (keep optional dependencies; hoisted layout):
   pnpm add -g @deepseek-ai/dsh@latest --node-linker=hoisted
   ```

   Check the connector's accepted `engines.dsh` range in `vendor/dsh-qwenwork-connect/package.json` (also summarized in Prerequisites). `@latest` is valid only while it stays inside that range; pin a compatible version when it does not.

2. Install the vendored connector into the `headless` profile:

   ```bash
   dsh plugin --profile headless add "file:$HOME/Codes/xqpmjh/plugins/plugins/agent-delegate/vendor/dsh-qwenwork-connect"
   ```

3. Log in with the browser device flow (writes `~/.dsh/qwenwork-desktop.json`; add `--site intl` for the international site):

   ```bash
   node ~/Codes/xqpmjh/plugins/plugins/agent-delegate/vendor/dsh-qwenwork-connect/dist/cli/login.mjs login
   node ~/Codes/xqpmjh/plugins/plugins/agent-delegate/vendor/dsh-qwenwork-connect/dist/cli/login.mjs status --json
   ```

   For a PAT, export `QWENWORK_PAT` in that terminal and run `login`; never pass the token as a `--pat` argument or paste it into a chat.

4. List the model IDs available to that login:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --list-models
   ```

   Set `QWENWORK_SITE=intl` for the international site. The helper reads the CLI credential file and prints `provider/model-id`; it does not print tokens.

5. Set the `headless` profile default model in `~/.dsh/profiles/headless/cordis.patch.yml`, keeping any existing rows and substituting a model ID from step 4:

   ```yaml
   - id: agent-default-model
     config:
       provider: qwenwork
       model: <model-id>
   ```

   Use `provider: qwenwork-intl` for the international site. The model ID is the part after `qwenwork/` (or `qwenwork-intl/`). For the catalog's default model this is `provider: qwenwork`, `model: deepseek-flash` (`qwenwork/deepseek-flash`).

6. Verify the profile and then the adapter:

   ```bash
   dsh --profile headless --json --permission-mode read-only --approval-policy never "只回答 pong"
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --dry-run -w . -- "只回答 pong"
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh -w . -l first-qwenwork -- "只回答 pong"
   ```

   The direct run is successful when the NDJSON stream ends with `"type":"final"`, `reason.kind` is `"completed"` and `text` is the answer; `agent-run` is successful when the record has `"ok": true` and `"result": "pong"`. DSH headless disables the host credential store, so the vendored plugin falls back to the CLI credential file written in step 3.

   Verified 2026-12-25 against DSH 0.3 and the vendored connector. With pnpm's default isolated linker DSH prints a non-fatal warning to stderr (`typert-loader ... @deepseek-ai/dsh-web ... Cannot find package 'zod'`); installing with `--node-linker=hoisted` (step 1) avoids it. Re-check `--list-models` and the headless event stream after a DSH upgrade.

## Doubao Work via official CLI

The official `doubao` CLI (`@bytedance/doubao-cli`) is Doubao's terminal/automation entry for 豆包工作. It runs without the desktop client and keeps its own login session (separate from the DoubaoWork desktop app's session; when logged in to the same Doubao account it uses that same account). The desktop app shows the account's remaining quota only in its UI, while the CLI exposes no quota command, so `--credits` reports the balance as unavailable. Run the install and login steps in your own terminal, outside Claude Code's Bash sandbox, because they write `~/Library/Application Support/doubao_cli` (macOS), `~/.local/share/doubao_cli` (Linux) or `%LOCALAPPDATA%\doubao_cli` (Windows) and need network access:

1. Install the CLI (Node.js `>=18`; the postinstall downloads and verifies the native runtime; npm 12 blocks install scripts unless allowed, so allowlist this package's postinstall):

   ```bash
   npm install -g @bytedance/doubao-cli --allow-scripts=@bytedance/doubao-cli --foreground-scripts
   ```

2. Log in and verify the account:

   ```bash
   doubao login
   doubao auth status --verify
   ```

3. List the models and reasoning efforts available to that account:

   ```bash
   doubao model list --json
   ```

4. Verify the adapter without spending quota, then with one real run:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao --dry-run -w . -- "只回答 pong"
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao -w . -l first-doubao -- "只回答 pong"
   ```

   `agent-run` is successful when the record has `"ok": true` and `"result": "pong"`.

The CLI's result JSON has no credits or token-usage field, so the adapter reports `credits: null`, `usage_source: "unknown"` and `models: []`, with wall-time `duration_ms`. The adapter defaults to model `person-deepseek-v4-1-flash-261017` (DeepSeek V4.1 Flash) and effort `high`; `--list-models` is authoritative for the account's model IDs and supported efforts. Re-check `--list-models` and the result JSON after a CLI upgrade (`doubao update`).

## Usage

```bash
# list adapters and their defaults
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --list-agents

# current models for an adapter (Qoder CLI, the QwenWork account used by DSH, or the Doubao account)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --list-models
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --list-models
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao --list-models

# balance when readable, credit history and next-run estimate (read-only; --json for parsing)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a auto --credits --json

# progress of running delegations: the plugin hook shows a live row in the conversation;
# --status / --watch are optional CLI views (--json for parsing)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --status
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --watch --interval 5

# resolve the command without spending Credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --dry-run -w /path/to/cwd -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --dry-run -w /path/to/cwd -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao --dry-run -w /path/to/cwd -- "task"

# run a task with the prompt read verbatim from a file (preferred for multi-line or shell-sensitive prompts)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w /path/to/cwd -l my-task --prompt-file /path/to/task.prompt.txt

# run with the prompt as an argument (simple prompts only) or through `-a auto`
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a auto -w /path/to/cwd -l my-task -- "task"
```

Options: `-a AGENT|auto` (default `qoder`), `-m MODEL`, `-r EFFORT` (adapter/model-dependent; `doubao` accepts `none|minimal|low|medium|high|xhigh|max`; see `--list-models`), `-w DIR` (default current directory), `-P PERMISSION_MODE` (adapter allowlist; anything else is rejected), `-k SESSION_KEY` (reuse a named session), `--new-session` (ignore the stored session id for `-k`), `-t MAX_TURNS`, `-l LABEL`, `--prompt-file PATH`, `--credits`, `--status`, `--watch [--interval SEC]`, `--json`, `--dry-run`, `--list-agents`, `--list-models`, `--` before a prompt that starts with `-`. A prompt can also be piped on stdin. `--prompt-file` cannot be combined with a prompt argument; the file content is read verbatim (trailing newlines trimmed). `qoder` allows `accept_edits|dont_ask` and accepts `-m/-r/-t`; `dsh` allows `read-only|workspace-write` and rejects `-m/-r/-t` (the model is selected in the DSH headless profile); `doubao` allows `ask_risky|always_allow` (default `ask_risky`; `always_allow` requires an explicit `-P always_allow`), accepts `-m/-r` (effort `none|minimal|low|medium|high|xhigh|max`, subject to the model's supported values shown by `--list-models`; defaults: model `person-deepseek-v4-1-flash-261017` / DeepSeek V4.1 Flash, effort `high`) and rejects `-t`.

## Session reuse (`-k`)

Related tasks can share one agent session: pass `-k <name>`. The first run creates a session and records its id in `state/sessions/<agent>/<name>.json` (0600, inside 0700 dirs); later runs pass `-r <id>` for `qoder`, `--session-id <id>` for `dsh`, or `--resume <id>` for `doubao`. `--new-session` ignores the stored id and starts a fresh session. Session history carries over, so keep one key per workstream and do not mix unrelated tasks. DSH rejects a resumed session when the working directory differs from the one recorded for that session; keep `-w` consistent for a `-k` key (do the same for `doubao`, which runs resumed sessions in the current `-C` directory).

Measured 2026-12-22 on Qoder CN with `DeepSeek-Flash` + effort `high` (cwd `tests/fixtures`):

| Call | Reported `credits` (session total) | `credits_run` | Wall time |
| :--- | :--- | :--- | :--- |
| fresh session, 2 turns | 1.5558 | 1.5558 | 1.9 s |
| resumed | 1.6182 | 0.0624 | 0.8 s |
| resumed | 1.6637 | 0.0455 | 0.7 s |

Qoder's `total_credits` is cumulative for the session; the adapter labels it `credits_scope: "session"`, and `agent-run` derives `credits_run` as the delta so later calls cost about 1/25–1/34 of a fresh session and finish in about half the wall time.

## Prompt files

For multi-line or shell-sensitive prompts write the prompt to a file and pass `--prompt-file PATH`; the runner reads the file verbatim (trailing newlines trimmed) and keeps the runner invocation on one line. The prompt file must be a regular file owned by you, under the directory where `agent-run` is invoked (not `/`, `$HOME` or an ancestor of `$HOME`) or `$TMPDIR`, and at most 4 MiB. Because `agent-run` runs outside the Bash sandbox, this check narrows what a prompt path can reach; it is a guard, not a sandbox boundary. A prompt written directly in the Bash command is risky either way: in double quotes backticks (for example `2026.06-processon-backup/`), `$` or quotes are expanded by the shell first and corrupt it; in single quotes a multi-line prompt puts newlines into the command, which stops the sandbox exclusion from matching. In both cases the CLI cannot reach its login store or state directory inside the sandbox and the run is not logged. The skills always write the prompt to a temp file and pass `--prompt-file`.

## Progress and running status

Each non-dry run with heartbeat enabled (default) writes a live record `running/<agent>-<pid>.json` (0600 in a 0700 directory) containing `run_id`, `pid`, `agent`, `label`, `cwd`, `model`, `effort`, `permission_mode`, `started_ts`/`started_epoch`, `heartbeat_ts`/`heartbeat_epoch`, `heartbeat_interval_s`, `caller_session` (from `CLAUDE_CODE_SESSION_ID`), `state_dir` and an optional `session_key`; it omits prompt and result text. A background heartbeat refreshes `heartbeat_epoch` every `AGENT_DELEGATE_HEARTBEAT_SEC` seconds (default 5; `0` disables running records and progress lines) and prints `agent-run: running <agent> (<label>) <Ns>` / `agent-run: finished ...` to stderr.

The live-record directory is `${CLAUDE_CONFIG_DIR:-~/.claude}/agent-delegate/running`, shared by the stable checkout runner and the installed plugin copy; `AGENT_DELEGATE_RUNNING_DIR` overrides it directly. Setting `AGENT_DELEGATE_STATE_DIR` moves only `runs.jsonl` and `sessions/` (default `<plugin>/state`) and does not move live records, so the hook and runner stay aligned. No ledger migration is needed.

With the plugin's mod hooks loaded (restart or `/reload-plugins` after install/update), progress appears automatically in the conversation: a one-second timer in `hooks/register.tsx` reads the running records whose `caller_session` matches this session and appends one named system row `agent-delegate.delegation` per run (`$.session.append`; fallback text plus `data` with `run_id`, `agent`, `label`, `model`, `effort`, `started_ts`, `started_epoch`). The `ui.render` hook `{plugin: 'agent-delegate', component: 'delegation'}` draws it as a `Progress` row: spinner, title (`agent-delegate · <agent> · <label>`), elapsed time and model/effort while running; when the live record disappears it reads the matching `run_id` record from the tail of `<state_dir>/runs.jsonl` (falling back to earlier chunks if the tail is truncated) and shows `done`/`failed`/`ended` with the final duration, reported `credits_run` (or `credits unreported`), model and effort. Run state is kept with the conversation (`lasts: 'transcript'`, latest 200 runs) so the row scrolls with the chat and reopens in history/resumed sessions. Rows whose session id does not match are ignored. A record is treated as stale when its process is no longer alive (checked with `kill -0`; when the pid cannot be checked, a heartbeat older than `max(3 * interval, 15s)` is used instead); a stale record without a ledger line finalizes as `ended`. A live process with a delayed heartbeat stays shown as running.

`--status` lists runs (`--json` for parsed output) with elapsed time, and marks a run `stale` when its pid is gone or its heartbeat is older than `max(3 * interval, 15s)`. `--watch [--interval SEC]` prints the same details and exits when no live runs remain; both read the live-record directory and never write state. The live record is removed at runner exit; a hard-killed run leaves a stale record that `--status` reports, `--watch` warns about, and the conversation row ends instead of spinning forever.

The mod hook reads only local metadata: `running/*.json` (agent, label, model, effort, cwd path, session id, state_dir, timestamps), the tail of `runs.jsonl` for the matching `run_id` (duration, ok, credits_run, usage_source), and appends a metadata row to the session transcript (the fields listed above; no prompt, result or error text); it makes no network calls.

## Credits and auto selection

`agent-run -a AGENT --credits [--json]` (or `-a auto --credits` for every adapter) is read-only and never writes state. `--json` prints `{"agents": [...]}` with one entry per requested adapter. It reports:

- `balance`: from the adapter's optional `adapter_balance` hook. `dsh` queries the QwenWork account overview through the vendored connector (`scripts/qwenwork-balance.mjs`, sharing `scripts/qwenwork-common.mjs` with `qwenwork-models.mjs`); `qoder` and `doubao` have no balance hook because their CLIs have no balance command, so `balance.available` is false with a hint on where remaining credits are shown (Qoder CN app / qoder.cn usage page; DoubaoWork desktop app UI, same account, not persisted locally).
- `history`: run count, reported `credits_run` samples, sum, median, p90, max and last run from `runs.jsonl`.
- `estimate`: next-run median/p90 from history, plus `remaining_runs_at_median`/`remaining_runs_at_p90`/`enough_for_p90` when a numeric balance is known. Agents whose CLI never reports credits (`dsh`, `doubao`) have `samples: 0`.

`-a auto` selects among adapters whose CLI resolves (adapters with an `adapter_bin`): it picks the available adapter with the highest known positive remaining balance, otherwise the unknown-balance adapter used least recently (never-used first), otherwise the least recently used known-exhausted adapter. The CLI default remains `qoder`. The chosen agent is recorded as `agent`, and the record also gets `requested_agent: "auto"` and `selection_reason`. `-a auto --credits` lists every adapter; `-a auto --list-models` is rejected.

Each run prints one pretty JSON record to stdout and appends one metadata line to `plugins/agent-delegate/state/runs.jsonl` (git-ignored; directory mode 0700, file 0600). The state line omits `prompt_preview`, `result` and `error` unless `AGENT_DELEGATE_LOG_CONTENT=1` is set. Exit code is 0 when `ok` is true, 1 when `is_error` is true or the adapter exits nonzero, 2 on usage errors.

Printed record fields: `ts`, `agent`, `label`, `model`, `reasoning_effort`, `cwd`, `permission_mode`, `prompt_preview` (first 200 chars), `exit_code`, `ok`, `session_key`, `resumed`, `credits_run`, `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `credits_scope`, `cost_usd`, `usage_source` (`reported` or `unknown`), `models`, `session_id`; `-a auto` runs add `requested_agent` (`"auto"`) and `selection_reason`. The state line keeps every field except `prompt_preview`, `result` and `error`. `credits` is the adapter-reported amount (for `qoder`, the session cumulative total); `credits_run` is this run's incremental cost. Sum `credits_run`, not `credits`.

## Adapters

`qoder`, `dsh` and `doubao` are available. Other local agents (Codex, Cursor, Trae) do not yet have a verified headless call plus usage output, so they are not adapters.

- `qoder`: resolves `qoderclicn` (`QODERCLICN_BIN`, the QwenWorkCN app bundle, then `PATH`), runs it with `-p <prompt> -o json -w <cwd> --permission-mode <perm>`, and normalizes its result JSON. `total_credits` is session-cumulative, so the adapter emits `credits_scope: "session"`; it has no `adapter_balance` hook (`--credits` reports balance unavailable with a hint pointing to the Qoder CN app / qoder.cn usage page).
- `dsh`: resolves `dsh` (`DSH_BIN` or `PATH`), runs `dsh --profile headless --json --permission-mode <read-only|workspace-write> --approval-policy never`, pipes the prompt through stdin, and parses the NDJSON stream from `session` to `final`. Sessions resume with `--session-id`; `-w` becomes the process cwd. `--approval-policy never` prevents unattended prompts from waiting on approvals; actions that would require approval are refused. The model/provider comes from the headless profile (`agent-default-model`), so `-m/-r/-t` are rejected. DSH headless events report token usage on `step_end` but not QwenWork credits, so `credits` stays `null`, `usage_source` is `"unknown"`, `models` is `[]`, and `duration_ms` is measured wall time. `adapter_balance` runs `scripts/qwenwork-balance.mjs`, which reads the logged-in QwenWork account overview (quota remaining/total/used and wallet balances, 10 s timeout, redacted errors) and prints one JSON object; it exits nonzero with `{"available": false, "error": ...}` when unavailable.
- `doubao`: resolves the official `doubao` binary (`DOUBAO_BIN`, then the installed `doubao_cli/app/current/doubao` runtime, then `PATH`), runs `doubao -C <cwd> [--resume <id>] -p - --permission-mode <perm> --output-format json` with the prompt on stdin, and normalizes the single `result` JSON line (`result.content`, `is_error`, `errors`, `error.code`, `session_id`, `subtype`). `-m`/`-r` map to `--model`/`--effort` (defaults: model `person-deepseek-v4-1-flash-261017` / DeepSeek V4.1 Flash, effort `high`); `-t` is rejected. The CLI result JSON has no credits or usage field, so `credits` stays `null`, `usage_source` is `"unknown"`, `models` is `[]`, and `duration_ms` is measured wall time. `ask_risky` is the default; headless runs have no approval channel, so actions that need confirmation are denied/refused. `always_allow` is available only as an explicit `-P always_allow` opt-in; the CLI's `ask_always` mode is not exposed. It has no `adapter_balance` hook; `--credits` reports balance unavailable (the DoubaoWork desktop app shows the same account's quota only in its UI).

`scripts/adapters/_template.sh` is the starting stub: globals `adapter_name`, `adapter_default_model`, `adapter_default_effort`, `adapter_default_permission`, `adapter_allowed_permissions`; required function `adapter_run` (inputs `AD_PROMPT`, `AD_MODEL`, `AD_EFFORT`, `AD_CWD`, `AD_PERM`, `AD_MAX_TURNS`, `AD_DRY_RUN`, `AD_RESUME_SESSION`); optional `adapter_list_models` and `adapter_balance` (prints one JSON object `{"available": true, "remaining": <number>, ...}` or `{"available": false, "error": "<reason>"}`, read by `--credits` and `-a auto`). `adapter_run` prints one normalized JSON object with keys `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `credits_scope` (`run` or `session`, cumulative), `cost_usd`, `usage_source`, `models`, `session_id`, and exits with the underlying CLI's status. When `AD_DRY_RUN=1` it must not call the CLI and prints `{"dry_run": true, "agent": "<name>", "command": [...]}`. `agent-run` validates the agent name, prompt, cwd, permission mode and session key, calls the adapter, augments metadata (adapter keys cannot override runner metadata), prints the record and logs it. `scripts/agent-state.py` implements `--status`, `--watch`, `--credits`, `-a auto` selection and the `running-start`/`running-beat` progress helpers for the runner.

## Limits

- Credits are logged only when the adapter reports them (`usage_source: "reported"`); adapters without a usage field (`dsh`, `doubao`) log `usage_source: "unknown"` and `credits: null`.
- `doubao` accepts prompts through stdin (`-p -`); the CLI limits stdin input to 1 MiB and the final prompt to 262,144 Unicode code points, and rejects empty input. The CLI shares one background service per account, so run one Doubao call at a time. Its default permission mode `ask_risky` has no approval channel in headless runs, so actions needing confirmation are denied/refused; pass `-P always_allow` explicitly when a task may run all operations without approval (`ask_always` is not exposed).
- `dsh` still requires the DeepSeek Harness runtime and Node.js; only the `dsh-qwenwork-connect` package itself is vendored. The vendored copy's upstream license and attribution are in `vendor/dsh-qwenwork-connect/LICENSE` and `UPSTREAM.md`.
- The prompt is passed to `qoderclicn` as an argument (`-p`); extremely large prompts are bounded by the OS argument limit.
- Long tasks can be launched with `run_in_background: true` from Claude Code; the runner itself is synchronous and does not poll the agent. It runs a background heartbeat that writes live running records and stderr progress lines, and the plugin hook shows a live conversation row (see "Progress and running status"); `--status` / `--watch` read the same records for CLI detail. A background task output file ends with the harness footer `[exited with code N]` after the JSON record, so parse the first JSON object with `json.JSONDecoder().raw_decode` instead of `json.loads` on the whole file.
- `state/` holds local run history (`runs.jsonl`, each metadata record including `run_id`) and named session maps (`sessions/<agent>/<key>.json`), is written 0600 inside 0700 directories, keeps metadata only by default (`AGENT_DELEGATE_LOG_CONTENT=1` opts into storing prompt/result/error text in the run log), and is never committed. `AGENT_DELEGATE_STATE_DIR` overrides the `state/` location. Transient running records (`<agent>-<pid>.json`, metadata only, removed on exit) live in `${CLAUDE_CONFIG_DIR:-~/.claude}/agent-delegate/running`; `AGENT_DELEGATE_RUNNING_DIR` overrides them directly. `--credits`, `--status` and `--watch` never write state; `--prompt-file` does not change what is logged.
- `--dry-run` exits 1 when the adapter cannot resolve its CLI or prints an error object (no state is written).
- Reusing a session key carries the conversation history into later calls; use a separate key or `--new-session` when the task must not see earlier context.
