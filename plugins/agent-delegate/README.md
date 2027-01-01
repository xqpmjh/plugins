# agent-delegate

Delegate self-contained tasks to local external agent CLIs through one headless runner and a normalized quota ledger. Adapters:

- `qoder` — Qoder CLI CN (`qoderclicn`, bundled with the QwenWorkCN desktop app), which spends the Qoder CN account's own Credits.
- `dsh` — DeepSeek Harness headless mode (`dsh --profile headless`) with the vendored MIT copy of QwenWork Connect, which spends the 千问办公 (QwenWork) account's credits. The connector is third-party, not an official QwenWork client; QwenWork's legal notice prohibits third-party automated access without written permission (account risk; see "QwenWork via DSH"), so `-a auto` skips `dsh` and it runs only with an explicit `-a dsh`.
- `doubao` — official Doubao CLI (`doubao`, `@bytedance/doubao-cli`) in headless `-p` mode, which spends the logged-in Doubao account's quota; run `agent-run --list-agents` for the current model, effort and permission defaults.
- `workbuddy` — CodeBuddy CLI (`codebuddy`, `@tencent-ai/codebuddy-code`) in headless `-p` mode for WorkBuddy, which uses the logged-in WorkBuddy/CodeBuddy account and reports per-run credits; run `agent-run --list-agents` for the current model, effort and permission defaults, and prefer the latest free hy-series model offered by `--list-models` when available.
- `opencode` — OpenCode CLI (`opencode`) in headless `run --format json` mode, using the provider configured in OpenCode (for example `OPENAI_API_KEY` or the free `opencode/*-free` models); without `-m` it tries the default model first and falls back to `opencode/mimo-v2.6-flash-free`, then `openrouter/z-ai/glm-5.3:free`, after a failed attempt; run `agent-run --list-agents` for the current model and permission defaults.

Status: Qoder was verified 2026-12-22 inside Claude Code's Bash sandbox through the excluded-command entry below: `DeepSeek-Flash` + reasoning effort `high` read a fixture file and returned its content (fresh session 1.556 Credits); resumed session calls cost 0.046–0.062 `credits_run`. DSH/QwenWork was verified 2026-12-25 outside the sandbox: `--list-models` returned 16 models for the logged-in account including `qwenwork/deepseek-flash`, a direct `dsh --profile headless --json` run returned `final` with `reason.kind: "completed"` and text `pong`, and `agent-run -a dsh` returned `ok: true`, `result: "pong"`, `credits: null`, `usage_source: "unknown"`. Doubao was verified 2026-12-26 through the runner: `agent-run -a doubao --list-models` listed 21 models for the logged-in account (default `person-deepseek-v4-1-flash-261017` / DeepSeek V4.1 Flash); a default `ask_risky` run returned `ok: true`, `result: "pong"`, a `session_id`, `duration_ms: 31460`, `credits: null`, `usage_source: "unknown"`; an explicit `-P always_allow -m person-deepseek-v4-1-flash-261017 -r high` run returned `ok: true`, `duration_ms: 17086`; and resuming the `-k smoke` session returned `resumed: true` with the same `session_id` in `duration_ms: 8250`. Only no-tool text tasks were exercised; `ask_risky` behavior when an action requires approval has not been tested. WorkBuddy was verified 2026-12-28 through the exempt stable runner after a fresh Chinese-site login with the TUI closed and the adapter's default `CODEBUDDY_BASE_URL=https://www.codebuddy.cn/v2` pin: `--list-models` printed 20 model IDs; a default headless run returned `ok: true`, `result: "pong"`, `credits: 0`, `usage_source: "reported"`, model `hy4.1-flash-free`, `duration_ms: 3223`; a second run 6 min 40 s later triggered a token refresh (`[AuthRefresh] succeeded: durationMs=2192`) and returned `ok: true` in `duration_ms: 3626`; explicit `-m deepseek-v4.1-flash` returned `credits: 1` in `duration_ms: 1427`; `dont_ask` (`dontAsk`) denied a Write tool call while `accept_edits` and `always_allow` created the file; `-k` session reuse returned `resumed: true` with the same `session_id`. The WorkBuddy desktop app had been logged out by an earlier CLI 401 chain; it was signed back in and kept quit during the initial runs, then reopened, and a follow-up run with the desktop app open triggered a token refresh (`[AuthRefresh] succeeded: durationMs=2203, sessionPublished=true`) and returned `ok: true`, `result: "pong"`, `credits: 0` in `duration_ms: 4507` while the desktop logout marker stayed unchanged and the desktop logs remained active. The test suite drives fake CLI stubs and spends no Credits. Runner controls added 2026-12-27 (`--prompt-file`, heartbeat / `--status` / `--watch`, `--credits`, `-a auto`) are covered by the stub suite; the live QwenWork balance query in `scripts/qwenwork-balance.mjs` was exercised through the exempt stable runner on 2026-12-27 and returned `available: true`, remaining 84.1565 credits (`个人免费版`), while qoder/doubao returned balance-unavailable hints. The conversation progress row (0.4.0 plugin mod hook) is covered by `claude plugin test .` for row append/state/timer behaviour; its visual drawing should be confirmed in a live session. OpenCode was probe-verified outside the Bash sandbox on 2026-12-29 with `opencode` v2.6.7: `opencode run --format json` returned JSONL events with `text` and `step_finish` (`reason`, `cost`, `tokens`) and `result: "pong"`; the free model `opencode/deepseek-v4.1-flash-free` returned `pong`; prompting via stdin, `--session` resume without replaying prior text, `provider.no-route` error events (exit 1), and `--agent plan` refusing a write were confirmed. Through the exempt stable runner on 2026-12-29: a default `plan` run returned `ok: true`, `result: "pong"`, `session_id`, `cost_usd: 0`, `credits: null`, `usage_source: "unknown"` in `duration_ms: 3292`; a second `-k smoke` run returned `resumed: true` with the same `session_id`; `-P build` created `write-probe.txt` with content `ok`; `--list-models` printed 90 model IDs; `--credits` reported balance unavailable with `samples: 0`. The `plan` agent refuses the edit tool but its permission config does not deny shell; the stub suite covers the adapter. On 2026-12-31, after `opencode auth login` connected OpenRouter, an explicit `-m openrouter/z-ai/glm-5.3:free` run returned `ok: true`, `result: "pong"`, `cost_usd: 0` in `duration_ms: 8981`, and a default run on `opencode/deepseek-v4.1-flash-free` still returned `pong` in `duration_ms: 2642`; the default-fails-then-fallback chain is covered by the stub suite (live fallback not exercised). A direct `-m opencode/mimo-v2.6-flash-free` run on 2026-12-31 returned `ok: true`, `result: "pong"`, `cost_usd: 0` in `duration_ms: 7595`; the fallback chain now tries `opencode/mimo-v2.6-flash-free` before `openrouter/z-ai/glm-5.3:free` (stub-covered). On 2027-01-01, `-a auto` started skipping adapters that declare `adapter_auto_exclude` (`dsh` declares it) and fallback retries started waiting on rate-limit failures (429/529, rate limit, usage/quota limit, numeric `Retry-After` up to 60 s; three consecutive rate-limit failures stop the chain); both are stub-covered.

## Skills

- `agent-delegate:delegate` — auto-triggered when a task should be handed to Qoder, DSH/QwenWork, Doubao, WorkBuddy/CodeBuddy or another local agent; callable as `/agent-delegate:delegate <prompt>` in delegation-first mode (decompose the prompt, delegate self-contained chunks as much as possible, and keep orchestration, permissions, integration and verification in this session). Invoking it without a prompt, auto-triggering it, or using an adapter wrapper (`/agent-delegate:qoder`, ...) stays one-shot.
- `agent-delegate:qoder` — explicit Qoder delegation: `/agent-delegate:qoder <task>` (adapter defaults; `agent-run --list-agents` prints them).
- `agent-delegate:qwenwork` — explicit 千问办公 delegation through DSH headless: `/agent-delegate:qwenwork <task>`.
- `agent-delegate:doubao` — explicit 豆包工作 delegation through the official Doubao CLI: `/agent-delegate:doubao <task>`.
- `agent-delegate:workbuddy` — explicit WorkBuddy delegation through the CodeBuddy CLI: `/agent-delegate:workbuddy <task>`.
- `agent-delegate:opencode` — explicit OpenCode delegation through the `opencode` CLI: `/agent-delegate:opencode <task>` (default model with automatic fallback; prefix `@glm-5.3` or `@ds` pins a model).

## Prerequisites

- `zsh` and `python3` (standard library only) are required by the runner and adapters.
- Qoder CLI CN is installed and logged in: `/Applications/QwenWorkCN.app/Contents/Resources/bin/qoderclicn status` reports the account, and `--list-models` lists models. Set `QODERCLICN_BIN` to point at another `qoderclicn` binary.
- For `dsh`: DeepSeek Harness `dsh` and Node.js matching the vendored connector's `engines` in `vendor/dsh-qwenwork-connect/package.json`, and `pnpm` on `PATH` for `dsh plugin`. Set `DSH_BIN` to point at another `dsh` binary. If `dsh` itself is installed with pnpm, keep optional dependencies enabled and use `--node-linker=hoisted` (step 1): the headless loader needs the platform package `node-addon-require-builtin-<platform>`, and the isolated linker also leaves `@deepseek-ai/dsh-web`'s undeclared `zod` import unresolved.
- For `doubao`: the official Doubao CLI (`@bytedance/doubao-cli`, Node.js `>=18`, macOS ARM64 / Windows x64 / Linux x64 or ARM64) installed and logged in. Set `DOUBAO_BIN` to point at another `doubao` binary or wrapper.
- For `workbuddy`: the CodeBuddy CLI (`codebuddy`; Homebrew `Tencent-CodeBuddy/tap/codebuddy-code`, or set `CODEBUDDY_BIN` to another binary) installed and logged in through the interactive TUI (`codebuddy` → `/login` → Chinese Site). Run the login outside the Bash sandbox, exit the TUI fully before headless calls, and run only one `codebuddy` process at a time.
- For `opencode`: OpenCode CLI (`opencode`) installed with the official installer (on this machine it lives at `~/.opencode/bin/opencode`; set `OPENCODE_BIN` to another binary) and a provider configured (`opencode auth list` showed `OPENAI_API_KEY` as an environment source in the probe; the free `opencode/*-free` models also ran). Connecting an OpenRouter account in OpenCode (`opencode auth login` → OpenRouter) is optional and enables the last fallback model `openrouter/z-ai/glm-5.3:free` (OpenRouter free-tier limits apply); the first fallback `opencode/mimo-v2.6-flash-free` is an OpenCode Zen free model and needs no extra provider. Run install, login and model checks outside the Bash sandbox: OpenCode writes `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.cache/opencode` and `~/.config/opencode` and needs network access.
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

Local deployment is checked and synced from the repository root with `python3 scripts/plugin-deploy.py status` and `update agent-delegate`; see root `DEPLOYMENT.md` for the stable runner and settings-exemption constraints.

## QwenWork via DSH

The connector is vendored at `plugins/agent-delegate/vendor/dsh-qwenwork-connect/` (MIT; source, tag and local changes in `UPSTREAM.md`). Nothing is installed from the `dsh-qwenwork-connect` npm package. Run these steps in your own terminal, outside Claude Code's Bash sandbox, because DSH initializes and writes `~/.dsh`:

**Third-party connector / account risk.** This path is not an official QwenWork client: `dsh-qwenwork-connect` is a third-party MIT project, and DSH headless calls QwenWork with the account credential file written by its device-flow login. The 千问办公 legal notice (effective 2026-10-10) prohibits any third-party agent or automated program from accessing, calling or operating QwenWork products and services without prior written permission and a compliance assessment (including account login/management, model calls and result generation), forbids hiding or disguising identity or authorization state, and reserves technical restrictions, risk measures (including account limits/bans) and liability claims. Use this adapter only if you accept that account risk; `-a auto` excludes `dsh`, so it runs only with an explicit `-a dsh`.

1. Install or upgrade DSH to a release accepted by the vendored connector:

   ```bash
   npm install -g @deepseek-ai/dsh@latest
   # or, with pnpm (keep optional dependencies; hoisted layout):
   pnpm add -g @deepseek-ai/dsh@latest --node-linker=hoisted
   ```

   Check the connector's accepted `engines` in `vendor/dsh-qwenwork-connect/package.json`. `@latest` is valid only while it stays inside that range; pin a compatible version when it does not.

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

The CLI's result JSON has no credits or token-usage field, so the adapter reports `credits: null`, `usage_source: "unknown"` and `models: []`, with wall-time `duration_ms`. Run `agent-run --list-agents` for the current model, effort and permission defaults; `--list-models` is authoritative for the account's model IDs and supported efforts. Re-check `--list-models` and the result JSON after a CLI upgrade (`doubao update`).

## WorkBuddy via CodeBuddy CLI

The CodeBuddy CLI (`codebuddy`, `@tencent-ai/codebuddy-code`) is WorkBuddy's terminal/automation entry; it shares the WorkBuddy account and SSO session. Its auth store is under `~/Library/Application Support/CodeBuddyExtension/Data/Public/auth/` (Windows `%LOCALAPPDATA%\CodeBuddyExtension\Data\Public\auth\`), and it writes `~/.codebuddy`. Run install and login steps in your own terminal, outside Claude Code's Bash sandbox:

1. Install the CLI (verified via Homebrew; set `CODEBUDDY_BIN` to use another binary or wrapper):

   ```bash
   brew install Tencent-CodeBuddy/tap/codebuddy-code
   ```

2. Log in through the interactive TUI:

   ```bash
   codebuddy
   ```

   Type `/login`, choose Chinese Site, complete the browser flow, then fully exit the TUI (Ctrl+C twice or `/exit`) before any headless call. Do not leave a TUI open beside headless runs: concurrent CLI processes share a rotating refresh token and can desynchronize, and a 401 can revoke the shared session and log out the WorkBuddy desktop app. Do not run `/logout`.

3. List models and check the resolved command (no spend):

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy --list-models
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy --dry-run -w . --prompt-file /path/to/task.prompt.txt
   ```

4. Run one task:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy -w . -l first-workbuddy --prompt-file /path/to/task.prompt.txt
   ```

   `agent-run` is successful when the record has `"ok": true` and `"result"` set.

The CLI's Chinese-site token is issued for `www.codebuddy.cn` while the default internal product endpoint is `https://copilot.tencent.com`; on the tested release the token-refresh path was pinned to the session domain and could fail the cross-endpoint guard, after which the 401 flow revoked the shared session and logged out the WorkBuddy desktop app. The adapter pins `CODEBUDDY_BASE_URL=https://www.codebuddy.cn/v2` by default (same origin as the token); override it with the `CODEBUDDY_BASE_URL` environment variable (or `~/.codebuddy/settings.json` `env`, which takes precedence) for international (`www.codebuddy.ai`) or self-hosted/enterprise deployments. With the default pin, a run 6+ minutes after login refreshed the token successfully (`[AuthRefresh] succeeded`) and the WorkBuddy desktop auth store was not revoked. A follow-up run with the WorkBuddy desktop app open also refreshed successfully (`[AuthRefresh] succeeded: durationMs=2203, sessionPublished=true`).

Run `agent-run --list-agents` for the current model, effort and permission defaults; on 2026-12-28 a simple default run reported `credits: 0` and a `deepseek-v4.1-flash` run reported `credits: 1`. `--list-models` is authoritative for the account's model IDs; `-m/-r/-t` are accepted. Permissions: `dont_ask` (`--permission-mode dontAsk`; headless runs deny tool actions that need approval), `accept_edits` (`--permission-mode acceptEdits`; file edits allowed), and explicit `always_allow` (`--dangerously-skip-permissions`; HIGH/CRITICAL actions remain approval-gated); anything else is rejected.

The CLI's `--output-format json` array ends with a `result` object (`result`, `is_error`, `subtype`, `errors`/`error`, `session_id`, `duration_ms`, `duration_api_ms`, `num_turns`, `total_cost_usd`, `usage`) and includes assistant messages whose `providerData.rawUsage.credit` is the per-run credit amount and `providerData.model`/`requestModelId` is the model. The adapter sums current-run `rawUsage.credit` and collects models from current-run assistant messages (the resumed output includes prior session history, excluded by message timestamp), sets `credits_scope: "run"`, and reports `usage_source: "reported"` when a numeric credit is present. It has no `adapter_balance` hook, so `--credits` reports balance unavailable with a hint; remaining credits are shown in the CodeBuddy/WorkBuddy app or account page.

## OpenCode CLI

OpenCode (`opencode`) is a terminal coding agent configured with its own providers (`opencode auth`; config files under `~/.config/opencode`, inspect with `opencode debug config`); the adapter drives `opencode run --format json` with the prompt on stdin and reads its JSONL event stream. Run install, login and model checks in your own terminal, outside Claude Code's Bash sandbox, because OpenCode writes `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.cache/opencode` and `~/.config/opencode` and needs network access:

1. Install OpenCode with the official installer (on the probe machine it installed to `~/.opencode/bin/opencode`; set `OPENCODE_BIN` to use another binary) and confirm the version:

   ```bash
   opencode --version
   ```

2. Check the configured provider and available models:

   ```bash
   opencode auth list
   opencode models
   ```

   The adapter defaults to `opencode/deepseek-v4.1-flash-free`; `--list-models` is authoritative for the account's model list. Other providers (for example `openai/*` models from `OPENAI_API_KEY`) work with `-m provider/model#variant`. Without `-m`, the runner tries the default model first and, when that attempt fails (`is_error` or a nonzero exit other than usage/missing-binary/interrupt codes) without producing output (`result` empty, `num_turns` absent or zero, `stop_reason` absent), retries the adapter's `adapter_fallback_models` (`opencode/mimo-v2.6-flash-free`, then `openrouter/z-ai/glm-5.3:free`) in order, once each, with the same prompt, continuing the failed attempt's `session_id` when it returned one. Attempts that already produced output or steps are not retried, to avoid repeating work. The final record's `model` is the model that succeeded, or the last attempted model when all attempts fail; `attempted_models` lists each attempt (`model`, `ok`, `error`; the ledger omits `error` unless `AGENT_DELEGATE_LOG_CONTENT=1`). The `openrouter/z-ai/glm-5.3:free` fallback requires OpenRouter connected in OpenCode (`opencode auth login` → OpenRouter); the Zen fallback uses the built-in free model; `-m` pins one model and disables the fallback. Rate-limit failures (429/529, rate limit, usage/quota limit, `Retry-After`) wait before the next model (backoff, see "Adapters"); three consecutive rate-limit failures stop the chain.

3. Verify the adapter without spending quota, then with one real run:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a opencode --dry-run -w . -- "只回答 pong"
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a opencode -w . -l first-opencode -- "只回答 pong"
   ```

   `agent-run` is successful when the record has `"ok": true` and `"result": "pong"`; the dry-run output includes the `fallback_models` list (`[]` when `-m` pins a model).

The JSONL stream contains `step_start`, optional `retry`, `text` (`part.text` is the answer), `tool_use`, `step_finish` (`part.reason`, `part.cost`, `part.tokens`) and `error` events; failure can also arrive as exit 1. Each `step_finish` is counted in `num_turns`; the adapter sums numeric `part.cost` values into `cost_usd` and reports `credits: null`, `usage_source: "unknown"`, and `models: []` (the observed v2.6.7 stream has no credits or model field; any `modelID`/`model` field present on an event is still collected). A run is successful only when the final `step_finish` reason is `stop` and a non-empty text result exists; a missing final step, `tool-calls`/other stop reasons, or empty text mark the run `is_error`. There is no balance command; `--credits` reports balance unavailable with a hint to the configured provider console. The JSONL schema is not formally documented and the CLI releases frequently: re-check the event stream after an OpenCode upgrade (probe verified 2026-12-29 on v2.6.7).

Permissions map to OpenCode agents: `plan` (default; `--agent plan`, denies the edit tool outside `~/.opencode/plan/*`; its permission config does not deny shell, so it is not a hard read-only sandbox), `build` (`--agent build`, allows edits and shell, `.env` reads stay `ask`), and `auto` (`--agent build --auto`, auto-approves permissions that are not explicitly denied). Headless `build` runs executed `write` and `shell` without `--auto` in the probe; use `plan` unless a task needs edits, and treat shell output as untrusted when `plan` might run commands. `-r` and `-t` are rejected (`--model provider/model#variant` carries a variant). Sessions resume with `--session <id>` and the resumed output does not replay prior text.

## Usage

```bash
# list adapters and their defaults
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --list-agents

# current models for an adapter (Qoder CLI, the QwenWork account used by DSH, Doubao, CodeBuddy/WorkBuddy, or OpenCode)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --list-models
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --list-models
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao --list-models
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy --list-models
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a opencode --list-models

# balance when readable, credit history and next-run estimate (read-only; --json for parsing)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy --credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a auto --credits --json

# progress of running delegations: the plugin hook shows a live row in the conversation;
# --status / --watch are optional CLI views (--json for parsing)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --status
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --watch --interval 5

# resolve the command without spending Credits
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder --dry-run -w /path/to/cwd -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh --dry-run -w /path/to/cwd -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao --dry-run -w /path/to/cwd -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy --dry-run -w /path/to/cwd -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a opencode --dry-run -w /path/to/cwd -- "task"

# run a task with the prompt read verbatim from a file (preferred for multi-line or shell-sensitive prompts)
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w /path/to/cwd -l my-task --prompt-file /path/to/task.prompt.txt

# run with the prompt as an argument (simple prompts only) or through `-a auto`
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a opencode -w /path/to/cwd -l my-task -- "task"
zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a auto -w /path/to/cwd -l my-task -- "task"
```

Options: `-a AGENT|auto` (default `qoder`), `-m MODEL`, `-r EFFORT` (adapter/model-dependent; `doubao` accepts `none|minimal|low|medium|high|xhigh|max`; see `--list-models`), `-w DIR` (default current directory), `-P PERMISSION_MODE` (adapter allowlist; anything else is rejected), `-k SESSION_KEY` (reuse a named session), `--new-session` (ignore the stored session id for `-k`), `-t MAX_TURNS`, `-l LABEL`, `--prompt-file PATH`, `--credits`, `--status`, `--watch [--interval SEC]`, `--json`, `--dry-run`, `--list-agents`, `--list-models`, `--` before a prompt that starts with `-`. A prompt can also be piped on stdin. `--prompt-file` cannot be combined with a prompt argument; the file content is read verbatim (trailing newlines trimmed). `qoder` allows `accept_edits|dont_ask` and accepts `-m/-r/-t`; `dsh` allows `read-only|workspace-write` and rejects `-m/-r/-t` (the model is selected in the DSH headless profile); `doubao` allows `ask_risky|always_allow` (`always_allow` requires an explicit `-P always_allow`), accepts `-m/-r` (effort `none|minimal|low|medium|high|xhigh|max`, subject to the model's supported values shown by `--list-models`) and rejects `-t`; `workbuddy` allows `dont_ask|accept_edits|always_allow` (`always_allow` requires an explicit `-P always_allow`) and accepts `-m/-r/-t` (effort `minimal|low|medium|high|xhigh|max`). `opencode` allows `plan|build|auto` (`plan` is the default, which denies the edit tool outside `~/.opencode/plan/*` but does not deny shell; `build` allows edits/shell, `auto` adds `--auto`), accepts `-m provider/model#variant` and rejects `-r/-t`; without `-m` it tries the default model and then `adapter_fallback_models` (`opencode/mimo-v2.6-flash-free`, then `openrouter/z-ai/glm-5.3:free`) after a failed attempt, while `-m` pins one model. Current defaults for every adapter are printed by `agent-run --list-agents`.

## Session reuse (`-k`)

Related tasks can share one agent session: pass `-k <name>`. The first run creates a session and records its id in `state/sessions/<agent>/<name>.json` (0600, inside 0700 dirs); later runs pass `-r <id>` for `qoder`, `--session-id <id>` for `dsh`, `--resume <id>` for `doubao` and `workbuddy`, or `--session <id>` for `opencode`. `--new-session` ignores the stored id and starts a fresh session. Session history carries over, so keep one key per workstream and do not mix unrelated tasks. DSH rejects a resumed session when the working directory differs from the one recorded for that session; keep `-w` consistent for a `-k` key (do the same for `doubao` and `workbuddy`, which run resumed sessions in the current directory, and for `opencode`).

Measured 2026-12-22 on Qoder CN with `DeepSeek-Flash` + effort `high` (cwd `tests/fixtures`):

| Call | Reported `credits` (session total) | `credits_run` | Wall time |
| :--- | :--- | :--- | :--- |
| fresh session, 2 turns | 1.5558 | 1.5558 | 1.9 s |
| resumed | 1.6182 | 0.0624 | 0.8 s |
| resumed | 1.6637 | 0.0455 | 0.7 s |

Qoder's `total_credits` is cumulative for the session; the adapter labels it `credits_scope: "session"`, and `agent-run` derives `credits_run` as the delta so later calls cost about 1/25–1/34 of a fresh session and finish in about half the wall time.

## Prompt files

For multi-line or shell-sensitive prompts write the prompt to a file and pass `--prompt-file PATH`; the runner reads the file verbatim (trailing newlines trimmed) and keeps the runner invocation on one line. The prompt file must be a regular file owned by you, under the directory where `agent-run` is invoked (not `/`, `$HOME` or an ancestor of `$HOME`), the runner's `$TMPDIR`, or the caller temp dir exported by Claude Code's Bash sandbox (`CLAUDE_CODE_TMPDIR` / `CLAUDE_TMPDIR`; the exempt runner may see a different `$TMPDIR` than the sandboxed caller), and at most 4 MiB. Because `agent-run` runs outside the Bash sandbox, this check narrows what a prompt path can reach; it is a guard, not a sandbox boundary. A prompt written directly in the Bash command is risky either way: in double quotes backticks (for example `2026.06-processon-backup/`), `$` or quotes are expanded by the shell first and corrupt it; in single quotes a multi-line prompt puts newlines into the command, which stops the sandbox exclusion from matching. In both cases the CLI cannot reach its login store or state directory inside the sandbox and the run is not logged. The skills always write the prompt to a temp file and pass `--prompt-file`.

## Progress and running status

Each non-dry run with heartbeat enabled (default) writes a live record `running/<agent>-<pid>.json` (0600 in a 0700 directory) containing `run_id`, `pid`, `agent`, `label`, `cwd`, `model`, `effort`, `permission_mode`, `started_ts`/`started_epoch`, `heartbeat_ts`/`heartbeat_epoch`, `heartbeat_interval_s`, `caller_session` (from `CLAUDE_CODE_SESSION_ID`), `state_dir` and an optional `session_key`; it omits prompt and result text. A background heartbeat refreshes `heartbeat_epoch` every `AGENT_DELEGATE_HEARTBEAT_SEC` seconds (default 5; `0` disables running records and progress lines) and prints `agent-run: running <agent> (<label>) <Ns>` / `agent-run: finished ...` to stderr.

The live-record directory is `${CLAUDE_CONFIG_DIR:-~/.claude}/agent-delegate/running`, shared by the stable checkout runner and the installed plugin copy; `AGENT_DELEGATE_RUNNING_DIR` overrides it directly. Setting `AGENT_DELEGATE_STATE_DIR` moves only `runs.jsonl` and `sessions/` (default `<plugin>/state`) and does not move live records, so the hook and runner stay aligned. No ledger migration is needed.

With the plugin's mod hooks loaded (restart or `/reload-plugins` after install/update), progress appears automatically in the conversation: a one-second timer in `hooks/register.tsx` reads the running records whose `caller_session` matches this session and appends one named system row `agent-delegate.delegation` per run (`$.session.append`; fallback text plus `data` with `run_id`, `agent`, `label`, `model`, `effort`, `started_ts`, `started_epoch`). The `ui.render` hook `{plugin: 'agent-delegate', component: 'delegation'}` draws the running row as a `Progress` spinner with title (`agent-delegate · <agent> · <label>`), elapsed time and model/effort; when the live record disappears it reads the matching `run_id` record from the tail of `<state_dir>/runs.jsonl` (falling back to earlier chunks if the tail is truncated) and replaces the spinner with a plain status line (no full-width progress bar): the title, a `✓`/`✗`/`•` mark colored green/red/yellow, `done`/`failed`/`ended` with the final duration, then reported `credits_run` (or `credits unreported`), model and effort. Run state is kept with the conversation (`lasts: 'transcript'`, latest 200 runs) so the row scrolls with the chat and reopens in history/resumed sessions. Rows whose session id does not match are ignored. A record is treated as stale when its process is no longer alive (checked with `kill -0`; permission denied counts as alive, matching `--status`; when the pid cannot be checked, a heartbeat older than `max(3 * interval, 15s)` is used instead); a stale record without a ledger line finalizes as `ended`. A live process with a delayed heartbeat stays shown as running.

`--status` lists runs (`--json` for parsed output) with elapsed time, and marks a run `stale` when its pid is gone or its heartbeat is older than `max(3 * interval, 15s)`. `--watch [--interval SEC]` prints the same details and exits when no live runs remain; both read the live-record directory and never write state. The live record is removed at runner exit; when only the runner process is hard-killed, the heartbeat sees its parent pid gone on the next tick (at most one interval later) and removes the record itself. A record left behind after the heartbeat also stopped is reported `stale` by `--status`, warned about by `--watch`, and the conversation row ends instead of spinning forever.

The mod hook reads only local metadata: `running/*.json` (agent, label, model, effort, cwd path, session id, state_dir, timestamps), the tail of `runs.jsonl` for the matching `run_id` (duration, ok, credits_run, usage_source), and appends a metadata row to the session transcript (the fields listed above; no prompt, result or error text); it makes no network calls.

## Credits and auto selection

`agent-run -a AGENT --credits [--json]` (or `-a auto --credits` for every adapter) is read-only and never writes state. `--json` prints `{"agents": [...]}` with one entry per requested adapter. It reports:

- `balance`: from the adapter's optional `adapter_balance` hook. `dsh` queries the QwenWork account overview through the vendored connector (`scripts/qwenwork-balance.mjs`, sharing `scripts/qwenwork-common.mjs` with `qwenwork-models.mjs`); `qoder`, `doubao`, `workbuddy` and `opencode` have no balance hook because their CLIs have no balance command, so `balance.available` is false with a hint on where remaining credits are shown (Qoder CN app / qoder.cn usage page; DoubaoWork desktop app UI, same account, not persisted locally; CodeBuddy/WorkBuddy app or account page, not persisted locally; OpenCode's configured provider console, such as the OpenCode Zen console or the provider account page).
- `history`: run count, reported `credits_run` samples, sum, median, p90, max and last run from `runs.jsonl`.
- `estimate`: next-run median/p90 from history, plus `remaining_runs_at_median`/`remaining_runs_at_p90`/`enough_for_p90` when a numeric balance is known; a zero median or p90 from recorded zero-cost samples reports `"unlimited"` for that `remaining_runs_at_*` field (and `enough_for_p90: true`). Agents whose CLI never reports credits (`dsh`, `doubao`, `opencode`) have `samples: 0`; `workbuddy` reports numeric per-run credits (`hy4.1-flash` 0, `deepseek-v4.1-flash` 1 observed on 2026-12-28). `opencode` reports token/cost fields in `step_finish` (`cost_usd`, summed per run) but no credits, so its `credits_run` stays null and `samples` is 0.

`-a auto` selects among adapters whose CLI resolves (adapters with an `adapter_bin`) and that do not declare `adapter_auto_exclude`: it picks the available adapter with the highest known positive remaining balance, otherwise the unknown-balance adapter used least recently (never-used first), otherwise the least recently used known-exhausted adapter. An adapter that sets `adapter_auto_exclude` (currently `dsh`, the third-party QwenWork connector) is skipped by `-a auto` but still runs with an explicit `-a <agent>`; when only excluded adapters resolve, `-a auto` exits 2 naming them. The CLI default remains `qoder`. The chosen agent is recorded as `agent`, and the record also gets `requested_agent: "auto"` and `selection_reason`. `-a auto --credits` lists every adapter; `-a auto --list-models` is rejected.

Each run prints one pretty JSON record to stdout and appends one metadata line to `plugins/agent-delegate/state/runs.jsonl` (git-ignored; directory mode 0700, file 0600). The state line omits `prompt_preview`, `result` and `error` unless `AGENT_DELEGATE_LOG_CONTENT=1` is set. Exit code is 0 when `ok` is true, 1 when `is_error` is true or the adapter exits nonzero, 2 on usage errors.

Printed record fields: `ts`, `agent`, `label`, `model`, `reasoning_effort`, `cwd`, `permission_mode`, `prompt_preview` (first 200 chars), `exit_code`, `ok`, `session_key`, `resumed`, `credits_run`, `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `credits_scope`, `cost_usd`, `usage_source` (`reported` or `unknown`), `models`, `session_id`; fallback runs add `attempted_models` (list of `{model, ok, error}`); `-a auto` runs add `requested_agent` (`"auto"`) and `selection_reason`. The state line keeps every field except `prompt_preview`, `result` and `error` (and drops `error` from `attempted_models` entries). `credits` is the adapter-reported amount (for `qoder`, the session cumulative total); `credits_run` is this run's incremental cost. Sum `credits_run`, not `credits`.

## Adapters

`qoder`, `dsh`, `doubao`, `workbuddy` and `opencode` are available. Other local agents (Codex, Cursor, Trae) do not yet have a verified headless call plus usage output, so they are not adapters.

- `qoder`: resolves `qoderclicn` (`QODERCLICN_BIN`, the QwenWorkCN app bundle, then `PATH`), runs it with `-p <prompt> -o json -w <cwd> --permission-mode <perm>`, and normalizes its result JSON. `total_credits` is session-cumulative, so the adapter emits `credits_scope: "session"`; it has no `adapter_balance` hook (`--credits` reports balance unavailable with a hint pointing to the Qoder CN app / qoder.cn usage page).
- `dsh`: resolves `dsh` (`DSH_BIN` or `PATH`), runs `dsh --profile headless --json --permission-mode <read-only|workspace-write> --approval-policy never`, pipes the prompt through stdin, and parses the NDJSON stream from `session` to `final`. It uses the third-party vendored QwenWork connector (account risk; see "QwenWork via DSH") and declares `adapter_auto_exclude`, so `-a auto` skips it. Sessions resume with `--session-id`; `-w` becomes the process cwd. `--approval-policy never` prevents unattended prompts from waiting on approvals; actions that would require approval are refused. The model/provider comes from the headless profile (`agent-default-model`), so `-m/-r/-t` are rejected. DSH headless events report token usage on `step_end` but not QwenWork credits, so `credits` stays `null`, `usage_source` is `"unknown"`, `models` is `[]`, and `duration_ms` is measured wall time. `adapter_balance` runs `scripts/qwenwork-balance.mjs`, which reads the logged-in QwenWork account overview (quota remaining/total/used and wallet balances, 10 s timeout, redacted errors) and prints one JSON object; it exits nonzero with `{"available": false, "error": ...}` when unavailable.
- `doubao`: resolves the official `doubao` binary (`DOUBAO_BIN`, then the installed `doubao_cli/app/current/doubao` runtime, then `PATH`), runs `doubao -C <cwd> [--resume <id>] -p - --permission-mode <perm> --output-format json` with the prompt on stdin, and normalizes the single `result` JSON line (`result.content`, `is_error`, `errors`, `error.code`, `session_id`, `subtype`). `-m`/`-r` map to `--model`/`--effort` (omit them to use the adapter defaults printed by `agent-run --list-agents`); `-t` is rejected. The CLI result JSON has no credits or usage field, so `credits` stays `null`, `usage_source` is `"unknown"`, `models` is `[]`, and `duration_ms` is measured wall time. Headless runs have no approval channel, so actions needing confirmation are denied/refused under the adapter's default permission mode. `always_allow` is available only as an explicit `-P always_allow` opt-in; the CLI's `ask_always` mode is not exposed. It has no `adapter_balance` hook; `--credits` reports balance unavailable (the DoubaoWork desktop app shows the same account's quota only in its UI).
- `workbuddy`: resolves `codebuddy`/`cbc` (`CODEBUDDY_BIN` or `PATH`), runs `codebuddy -p --output-format json --permission-mode dontAsk|acceptEdits` (or `--dangerously-skip-permissions` for explicit `always_allow`), `[--resume <id>]`, `[--model <id>]`, `[--effort <level>]`, `[--max-turns <n>]` with the prompt on stdin and cwd set by `cd`, and sets `CODEBUDDY_BASE_URL` to the CN endpoint unless already set (CN AuthRefresh cross-site 401 workaround; see the WorkBuddy section). It parses the JSON array (or NDJSON) from `--output-format json`, takes the last `result` object (`result`, `is_error`, `subtype`, `errors`/`error.code`, `session_id`, `duration_ms`, `duration_api_ms`, `num_turns`, `total_cost_usd`), and extracts per-run `credits` from assistant `providerData.rawUsage.credit` and `models` from `providerData.model`/`requestModelId`. Resumed output includes prior session messages, so only assistant messages timestamped at or after the run start contribute to `credits`/`models`; `credits_scope` is `"run"`, `usage_source` is `"reported"` when a numeric credit is present, and `cost_usd` comes from `total_cost_usd`. Model, effort and permission defaults come from the adapter (`agent-run --list-agents`); `-m/-r/-t` are accepted. It has no `adapter_balance` hook; `--credits` reports balance unavailable (remaining credits are shown in the CodeBuddy/WorkBuddy app or account page).
- `opencode`: resolves `opencode` (`OPENCODE_BIN`, `~/.opencode/bin/opencode`, `${XDG_BIN_HOME:-$HOME/.local/bin}/opencode`, then `PATH`), runs `opencode run --format json --agent plan|build [--auto] [--session <id>] [--model <id>]` with the prompt on stdin and cwd set by `cd`. It parses JSONL events (`step_start`, `retry`, `text`, `tool_use`, `step_finish`, `error`), takes the final message's text parts as `result`, sums finite `step_finish.part.cost` values into `cost_usd`, counts `step_finish` events as `num_turns`, and reports `usage_source: "unknown"`, `credits: null`, `models: []` on the observed stream (any `modelID`/`model` field is still collected), and `session_id` from the event stream (falling back to the resumed id). Success requires a final `step_finish` reason `stop` and non-empty text (a missing final step or another terminal reason marks `is_error`); resumed output does not replay prior text. `plan` (`--agent plan`) is the default and denies the edit tool outside `~/.opencode/plan/*`, but its permission config does not deny shell; `build` (`--agent build`) allows edits/shell; `auto` (`--agent build --auto`) auto-approves non-denied permissions; `-r` and `-t` are rejected. It has no `adapter_balance` hook; `--credits` reports balance unavailable (remaining quota/credits are shown by the configured provider).

`scripts/adapters/_template.sh` is the starting stub: globals `adapter_name`, `adapter_default_model`, `adapter_default_effort`, `adapter_default_permission`, `adapter_allowed_permissions` (and optional `adapter_fallback_models`, an array tried in order when `-m` is omitted and an attempt fails; and optional `adapter_auto_exclude`, a non-empty reason that makes `-a auto` skip the adapter while explicit `-a <name>` still works); required function `adapter_run` (inputs `AD_PROMPT`, `AD_MODEL`, `AD_EFFORT`, `AD_CWD`, `AD_PERM`, `AD_MAX_TURNS`, `AD_DRY_RUN`, `AD_RESUME_SESSION`); optional `adapter_list_models` and `adapter_balance` (prints one JSON object `{"available": true, "remaining": <number>, ...}` or `{"available": false, "error": "<reason>"}`, read by `--credits` and `-a auto`). `adapter_run` prints one normalized JSON object with keys `is_error`, `result`, `error`, `error_code`, `subtype`, `stop_reason`, `num_turns`, `duration_ms`, `duration_api_ms`, `credits`, `credits_scope` (`run` or `session`, cumulative), `cost_usd`, `usage_source`, `models`, `session_id`, and exits with the underlying CLI's status. When `AD_DRY_RUN=1` it must not call the CLI and prints `{"dry_run": true, "agent": "<name>", "command": [...]}`; the runner adds `fallback_models` (the fallback list, `[]` when `-m` pins a model) to that doc. `agent-run` validates the agent name, prompt, cwd, permission mode and session key, calls the adapter (retrying `adapter_fallback_models` after a failed attempt with no output (`result`, `num_turns` and `stop_reason` all empty) when `-m` is omitted, except exit codes 2/126/127/130/143), augments metadata (adapter keys cannot override runner metadata, plus `attempted_models` after a fallback), prints the record and logs it. Before the next fallback model, a rate-limit failure (429/529, rate limit, usage/quota limit, `Retry-After`) waits 1s→2s→4s with jitter (or a numeric `Retry-After` up to 60 s) and three consecutive rate-limit failures stop the chain; a `Retry-After` over 60 s skips the wait and tries the next model, and `AGENT_DELEGATE_BACKOFF_BASE` (seconds, default 1; `0` disables the wait) overrides the base delay. `scripts/agent-state.py` implements `--status`, `--watch`, `--credits`, `-a auto` selection and the `running-start`/`running-beat` progress helpers for the runner; `scripts/agent_run_helper.py` holds the runner's Python steps (prompt-file validation, attempt parsing and backoff classification, record assembly).

## Limits

- Credits are logged only when the adapter reports them (`usage_source: "reported"`); adapters without a usage field (`dsh`, `doubao`) or without a credits field (`opencode`) log `usage_source: "unknown"` and `credits: null`. `workbuddy` reports per-run credits from assistant `providerData.rawUsage.credit` (`credits_scope: "run"`; `hy4.1-flash` reported 0, `deepseek-v4.1-flash` 1 in a simple run on 2026-12-28); resumed output's prior session messages are excluded from the current-run sum. Check the result's credits before relying on a model being free.
- `doubao` accepts prompts through stdin (`-p -`); the CLI limits stdin input to 1 MiB and the final prompt to 262,144 Unicode code points, and rejects empty input. The CLI shares one background service per account, so run one Doubao call at a time. Its default permission mode `ask_risky` has no approval channel in headless runs, so actions needing confirmation are denied/refused; pass `-P always_allow` explicitly when a task may run all operations without approval (`ask_always` is not exposed).
- `dsh` still requires the DeepSeek Harness runtime and Node.js; only the `dsh-qwenwork-connect` package itself is vendored. The vendored copy's upstream license and attribution are in `vendor/dsh-qwenwork-connect/LICENSE` and `UPSTREAM.md`. The connector is third-party and not an official QwenWork client (account risk; see "QwenWork via DSH"); `-a auto` skips `dsh`.
- The prompt is passed to `qoderclicn` as an argument (`-p`); extremely large prompts are bounded by the OS argument limit. `workbuddy` passes the prompt on stdin (`codebuddy -p ... < prompt-file`) and accepts `--prompt-file` up to the runner's 4 MiB limit.
- `workbuddy` pins `CODEBUDDY_BASE_URL` to the CN login site by default (see the WorkBuddy section; override via the environment or `~/.codebuddy/settings.json` `env`) and assumes one CLI process at a time: concurrent TUI/headless processes share a rotating refresh token and can desynchronize, and a CLI 401 can revoke the shared WorkBuddy session and log out the desktop app. Keep the TUI closed while running headless calls; the WorkBuddy desktop app may stay open (a 2026-12-28 probe with the desktop app open refreshed the token and succeeded). It has no balance command (remaining credits are shown in the CodeBuddy/WorkBuddy app or account page).
- Long tasks can be launched with `run_in_background: true` from Claude Code; the runner itself is synchronous and does not poll the agent. It runs a background heartbeat that writes live running records and stderr progress lines, and the plugin hook shows a live conversation row (see "Progress and running status"); `--status` / `--watch` read the same records for CLI detail. A background task output file ends with the harness footer `[exited with code N]` after the JSON record, so parse the first JSON object with `json.JSONDecoder().raw_decode` instead of `json.loads` on the whole file.
- `opencode` headless `run --format json` has no formally documented event schema; the adapter was verified against v2.6.7 (2026-12-29). Its observed JSONL stream omits model ids, so `models` is `[]` (any `modelID`/`model` field would be collected), and it reports `cost_usd`/tokens but no credits; `usage_source` stays `"unknown"` and `credits` stays `null`. Success requires a final `step_finish` reason `stop` and non-empty text; a missing final step or other terminal reason is marked `is_error` as an incomplete run. `plan` is the default (`--agent plan`; denies the edit tool outside `~/.opencode/plan/*`, but its permission config does not deny shell); `build`/`auto` run tools in headless mode without an interactive approval channel (with `build`, `.env` reads remain `ask`; `auto` auto-approves non-denied ask rules). Prompt input is sent on stdin. Without `-m`, a failed attempt that produced no output (`result`, `num_turns` and `stop_reason` all empty; exit codes other than 2/126/127/130/143) is retried in order with `opencode/mimo-v2.6-flash-free` and then `openrouter/z-ai/glm-5.3:free` (the OpenRouter step requires OpenRouter connected in OpenCode; final `model` is the model that succeeded or the last attempted model when all fail, and `attempted_models` records the chain); attempts that already produced output or steps are not retried, and `-m` pins one model. Rate-limit failures wait before the next model (1s→2s→4s with jitter or a numeric `Retry-After` up to 60 s; a larger `Retry-After` skips the wait; three consecutive rate-limit failures stop the chain). Re-check `opencode run --help`, `opencode models`, and the event stream after an OpenCode upgrade.
- `state/` holds local run history (`runs.jsonl`, each metadata record including `run_id`) and named session maps (`sessions/<agent>/<key>.json`), is written 0600 inside 0700 directories, keeps metadata only by default (`AGENT_DELEGATE_LOG_CONTENT=1` opts into storing prompt/result/error text in the run log), and is never committed. `AGENT_DELEGATE_STATE_DIR` overrides the `state/` location. Transient running records (`<agent>-<pid>.json`, metadata only, removed on exit) live in `${CLAUDE_CONFIG_DIR:-~/.claude}/agent-delegate/running`; `AGENT_DELEGATE_RUNNING_DIR` overrides them directly. `--credits`, `--status` and `--watch` never write state; `--prompt-file` does not change what is logged.
- `--dry-run` exits 1 when the adapter cannot resolve its CLI or prints an error object (no state is written).
- Reusing a session key carries the conversation history into later calls; use a separate key or `--new-session` when the task must not see earlier context.
