---
name: qwenwork
description: Run one task on 千问办公 (QwenWork) through DeepSeek Harness headless and the vendored QwenWork Connect plugin using agent-delegate. Use when the user invokes /agent-delegate:qwenwork or explicitly asks to run a task on 千问办公 / QwenWork credits.
argument-hint: "<task for QwenWork>"
---

# QwenWork delegation

The user's task is the argument to this skill. Follow the contract in the
`agent-delegate:delegate` skill; QwenWork/DSH specifics:

- Runner (whole single-line bare Bash command, no `cd`/pipes/`;`/newlines):

  ```bash
  zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh -w "<cwd>" -l <label> --prompt-file <path>
  ```

- Write the task prompt to a temp file and pass `--prompt-file <path>` (delegate skill steps 4–5);
  never inline a multi-line, backtick or `$` prompt in the shell command.
- Setup prerequisite: DSH and Node.js matching the vendored connector's `engines` in
  `vendor/dsh-qwenwork-connect/package.json`, the vendored connector installed in
  the `headless` profile, a logged-in QwenWork CLI credential file, and `agent-default-model`
  set to a QwenWork model in the headless profile. See the plugin README section "QwenWork via
  DSH". Do not attempt login or profile edits from inside Claude Code's Bash sandbox.
- Account risk: this adapter uses the third-party, non-official `dsh-qwenwork-connect` connector
  with the QwenWork account credential file it writes. QwenWork's legal notice (effective
  2026-10-10) prohibits third-party agents and automated programs from accessing or operating
  QwenWork without prior written permission; account limits or bans are possible. `-a auto`
  skips `dsh`; use this skill only when the user explicitly asks for QwenWork/DSH.
- The model/provider comes from the headless profile; the adapter rejects `-m/-r/-t`.
  `... agent-run -a dsh --list-models` lists model IDs for the logged-in account (set
  `QWENWORK_SITE=intl` for the international site).
- Permissions: run `... agent-run --list-agents` for the default; `-P workspace-write` or `-P read-only` are accepted, anything else is rejected.
  DSH headless is invoked with `--approval-policy never`, so actions needing manual approval are
  refused.
- Before spending, `--dry-run` prints the resolved command, stdin text and costs nothing.
  `... agent-run -a dsh --credits` queries the live QwenWork balance (remaining/total/used when the
  connector can read it) and shows the history estimate; report the balance and whether it covers
  the estimated next run before spending.
- Related follow-up tasks: add `-k <workstream>` to resume the same DSH session; keep the same
  `-w` cwd when resuming; `--new-session` starts it over. When DSH's result needs fixes, send the
  follow-up back to DSH with the same `-k` and concrete evidence instead of editing locally; take
  over locally only when the user asks or for trivial verification/glue.
- Split work into small chunks (for example 1–2 generated images per call) and verify each
  result before the next; state the chunk plan and estimate for large tasks.
- The task prompt must be self-contained (the DSH agent does not see this conversation):
  state the cwd, goal, files, constraints, acceptance checks, and expected output.
- Small chunks run in the foreground (visible running shell). Long tasks: run the same bare
  command with Bash `run_in_background: true`; progress appears automatically in the conversation
  as an `agent-delegate` row (spinner, elapsed time, model/effort, then final status, duration and
  credits or `credits unreported`), kept in history/resume. No manual `--watch` needed; `--status`
  / `--watch` are optional CLI views. Background launching, result parsing and verification follow the
  `agent-delegate:delegate` contract.
- Check `ok`, `is_error`, `error`, `result`, `session_id`, `usage_source` before reporting
  success. The headless event stream does not report QwenWork credits, so `credits` and
  `credits_run` are `null` and `usage_source` is `"unknown"`; report that
  instead of inventing a credit amount. With pnpm's isolated DSH install DSH may print a
  non-fatal `typert-loader ... Cannot find package 'zod'` warning to stderr; judge success
  from the JSON record (`ok: true`), not the warning.
- Run one QwenWork/DSH call at a time by default and leave 1–2 s between starts; do not fan out
  concurrent calls without user approval.
