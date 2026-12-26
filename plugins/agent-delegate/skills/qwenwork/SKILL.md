---
name: qwenwork
description: Run one task on 千问办公 (QwenWork) through DeepSeek Harness headless and the vendored QwenWork Connect plugin using agent-delegate. Use when the user invokes /agent-delegate:qwenwork or explicitly asks to run a task on 千问办公 / QwenWork credits.
argument-hint: "<task for QwenWork>"
---

# QwenWork delegation

The user's task is the argument to this skill. Follow the contract in the
`agent-delegate:delegate` skill; QwenWork/DSH specifics:

- Runner (whole bare Bash command, no `cd`/pipes/`;`):

  ```bash
  zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a dsh -w "<cwd>" -l <label> -- "<task>"
  ```

- Setup prerequisite: DSH matching the vendored connector's `engines.dsh` range
  (`^0.3.0-rc.1 || ^0.4.0-alpha.1`), the vendored connector installed in
  the `headless` profile, a logged-in QwenWork CLI credential file, and `agent-default-model`
  set to a QwenWork model in the headless profile. See the plugin README section "QwenWork via
  DSH". Do not attempt login or profile edits from inside Claude Code's Bash sandbox.
- The model/provider comes from the headless profile; the adapter rejects `-m/-r/-t`.
  `... agent-run -a dsh --list-models` lists model IDs for the logged-in account (set
  `QWENWORK_SITE=intl` for the international site).
- Permissions: `-P workspace-write` (default) or `-P read-only`; anything else is rejected.
  DSH headless is invoked with `--approval-policy never`, so actions needing manual approval are
  refused.
- Before spending, `--dry-run` prints the resolved command, stdin text and costs nothing.
- Related follow-up tasks: add `-k <workstream>` to resume the same DSH session; keep the same
  `-w` cwd when resuming; `--new-session` starts it over.
- The task prompt must be self-contained (the DSH agent does not see this conversation):
  state the cwd, goal, files, constraints, acceptance checks, and expected output.
- Long task: run the same bare command with Bash `run_in_background: true`; background launching,
  result parsing and verification follow the `agent-delegate:delegate` contract.
- Check `ok`, `is_error`, `error`, `result`, `session_id`, `usage_source` before reporting
  success. The headless event stream does not report QwenWork credits, so `credits` and
  `credits_run` are `null` and `usage_source` is `"unknown"`; report that
  instead of inventing a credit amount. With pnpm's isolated DSH install DSH may print a
  non-fatal `typert-loader ... Cannot find package 'zod'` warning to stderr; judge success
  from the JSON record (`ok: true`), not the warning.
- Run one QwenWork/DSH call at a time by default and leave 1–2 s between starts; do not fan out
  concurrent calls without user approval.
