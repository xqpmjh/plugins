---
name: workbuddy
description: Run one task on WorkBuddy through the CodeBuddy CLI (`codebuddy`, @tencent-ai/codebuddy-code) using agent-delegate. Use when the user invokes /agent-delegate:workbuddy or explicitly asks to run a task on WorkBuddy / CodeBuddy CLI / codebuddy.
argument-hint: "<task for WorkBuddy>"
---

# WorkBuddy / CodeBuddy delegation

The user's task is the argument to this skill. Follow the contract in the
`agent-delegate:delegate` skill; WorkBuddy specifics:

- Runner (whole single-line bare Bash command, no `cd`/pipes/`;`/newlines):

  ```bash
  zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a workbuddy -w "<cwd>" -l <label> --prompt-file <path>
  ```

- Write the task prompt to a temp file and pass `--prompt-file <path>` (delegate skill steps 4–5);
  never inline a multi-line, backtick or `$` prompt in the shell command.
- Setup prerequisite: the CodeBuddy CLI `codebuddy` (Homebrew `Tencent-CodeBuddy/tap/codebuddy-code`,
  or set `CODEBUDDY_BIN` to another binary) is installed and logged in through the interactive TUI
  (`codebuddy` → `/login` → Chinese Site). Log in outside Claude Code's Bash sandbox and fully exit
  the TUI before running headless calls. Run only one `codebuddy` process at a time (TUI and headless
  calls share a rotating refresh token and can desynchronize each other); the WorkBuddy desktop app
  itself may stay open.
- The adapter pins `CODEBUDDY_BASE_URL=https://www.codebuddy.cn/v2` by default to avoid the CN
  AuthRefresh cross-site 401 (login domain `www.codebuddy.cn` vs product endpoint
  `copilot.tencent.com`), which can also revoke the shared session and log out the WorkBuddy desktop
  app. Override with `CODEBUDDY_BASE_URL` in the environment (or `~/.codebuddy/settings.json` `env`)
  for international or enterprise deployments.
- Defaults: model `hy4.1-flash` and effort `high`; override with `-m <id>` and
  `-r minimal|low|medium|high|xhigh|max`. Model priority: the latest free hy-series model first
  (`hy4.1-flash` currently reports 0 credits); second choice is `deepseek-v4.1-flash` (observed to
  spend credits). `... agent-run -a workbuddy --list-models` lists the models from `codebuddy --help`
  and is authoritative.
- Permissions: `-P dont_ask` (default; `--permission-mode dontAsk`; headless runs deny actions that
  need approval, so writes are refused), `-P accept_edits` (`--permission-mode acceptEdits`; file
  edits allowed), or `-P always_allow` (`--dangerously-skip-permissions`; only when the user
  explicitly asks for full-access permission in this request; HIGH/CRITICAL actions remain
  approval-gated). Anything else is rejected.
- Before spending, `--dry-run` prints the resolved command and costs nothing.
  `... agent-run -a workbuddy --credits` shows history/estimate and reports balance unavailable
  (`codebuddy` has no balance command; the CodeBuddy/WorkBuddy app or account page shows remaining
  credits). Credits for each run are parsed from the CLI result's assistant messages
  (`providerData.rawUsage.credit`); `usage_source` is `"reported"` when present and `credits_scope`
  is `"run"` (resumed output includes prior session history, which the adapter excludes from the
  current run's credits and models). Report `credits_run` instead of inventing a balance.
- Related follow-up tasks: add `-k <workstream>` to resume the same CodeBuddy session
  (`--resume <session_id>`); keep the same `-w` cwd; `--new-session` starts it over. When the result
  needs fixes, send the follow-up back with the same `-k` and concrete evidence instead of editing
  locally; take over locally only when the user asks or for trivial verification/glue.
- Split work into small chunks and verify each result before the next; state the chunk plan and
  estimate for large tasks.
- The task prompt must be self-contained (CodeBuddy does not see this conversation): state the cwd,
  goal, files, constraints, acceptance checks, and expected output.
- Small chunks run in the foreground (visible running shell). Long tasks: run the same bare
  command with Bash `run_in_background: true`; progress appears automatically in the conversation
  as an `agent-delegate` row (spinner, elapsed time, model/effort, then final status, duration and
  credits or `credits unreported`), kept in history/resume. No manual `--watch` needed; `--status`
  / `--watch` are optional CLI views. Background launching, result parsing and verification follow the
  `agent-delegate:delegate` contract.
- Check `ok`, `is_error`, `error`, `result`, `session_id`, `credits_run`, `models` and `usage_source`
  before reporting success. Run one CodeBuddy CLI call at a time by default and leave 1–2 s between
  starts; a 401 in the CLI can revoke the shared WorkBuddy session and log out the desktop app.
