---
name: doubao
description: Run one task on 豆包工作 (Doubao Work) through the official Doubao CLI (@bytedance/doubao-cli, `doubao`) using agent-delegate. Use when the user invokes /agent-delegate:doubao or explicitly asks to run a task on 豆包工作 / Doubao / 豆包 CLI.
argument-hint: "<task for Doubao>"
---

# Doubao Work delegation

The user's task is the argument to this skill. Follow the contract in the
`agent-delegate:delegate` skill; Doubao specifics:

- Runner (whole single-line bare Bash command, no `cd`/pipes/`;`/newlines):

  ```bash
  zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a doubao -w "<cwd>" -l <label> --prompt-file <path>
  ```

- Write the task prompt to a temp file and pass `--prompt-file <path>` (delegate skill steps 4–5);
  never inline a multi-line, backtick or `$` prompt in the shell command.
- Setup prerequisite: the official Doubao CLI is installed (`npm install -g @bytedance/doubao-cli
  --allow-scripts=@bytedance/doubao-cli --foreground-scripts`; npm 12 blocks the postinstall download
  unless the package is allowlisted) and logged in (`doubao login`; check with `doubao auth status --verify`). Its login store is separate
  from the DoubaoWork desktop app's session, but when signed in to the same Doubao account it uses that same account (the desktop app shows the quota only in its UI). Do not attempt install or login from inside Claude Code's Bash
  sandbox.
- Use the adapter defaults (`... agent-run --list-agents` prints model, effort and
  permission); override with `-m <id or unique name>` and `-r none|minimal|low|medium|high|xhigh|max`
  (subject to the model's supported values).
  `... agent-run -a doubao --list-models` lists the models and efforts available to the logged-in
  account (authoritative).
- Permissions: run `... agent-run --list-agents` for the default mode; `-P always_allow`
  is the only override accepted. Headless runs have no approval channel, so under the default
  permission mode actions that need confirmation are denied/refused; use `-P always_allow` only
  when the user explicitly asks for full-access permission in this request.
- Before spending, `--dry-run` prints the resolved command, stdin text and costs nothing.
  `... agent-run -a doubao --credits` shows the history estimate and reports balance unavailable:
  the Doubao CLI has no quota command. The DoubaoWork desktop app shows the same account's quota
  only in its UI (not in local data); say remaining is unknown instead of inventing a number.
- Related follow-up tasks: add `-k <workstream>` to resume the same Doubao session; keep the same
  `-w` cwd; `--new-session` starts it over. When Doubao's result needs fixes, send the follow-up
  back to Doubao with the same `-k` and concrete evidence instead of editing locally; take over
  locally only when the user asks or for trivial verification/glue.
- Split work into small chunks (for example 1–2 generated images per call) and verify each
  result before the next; state the chunk plan and estimate for large tasks.
- The task prompt must be self-contained (Doubao does not see this conversation): state the cwd,
  goal, files, constraints, acceptance checks, and expected output.
- Small chunks run in the foreground (visible running shell). Long tasks: run the same bare
  command with Bash `run_in_background: true`; progress appears automatically in the conversation
  as an `agent-delegate` row (spinner, elapsed time, model/effort, then final status, duration and
  credits or `credits unreported`), kept in history/resume. No manual `--watch` needed; `--status`
  / `--watch` are optional CLI views. Background launching, result parsing and verification follow the
  `agent-delegate:delegate` contract.
- Check `ok`, `is_error`, `error`, `result`, `session_id`, `usage_source` before reporting success.
  The CLI result JSON has no credits or token usage field, so `credits` and `credits_run` are `null`
  and `usage_source` is `"unknown"`; report that instead of inventing a credit amount.
- Run one Doubao call at a time by default and leave 1–2 s between starts; the CLI uses a shared
  background service per account, and concurrent instances can collide on its lock.
