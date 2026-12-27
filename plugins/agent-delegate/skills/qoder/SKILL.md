---
name: qoder
description: Run one task on Qoder CN CLI with the user's Qoder Credits through agent-delegate (defaults DeepSeek-Flash and reasoning effort high). Use when the user invokes /agent-delegate:qoder or explicitly asks to run a task on Qoder / Qoder CN.
argument-hint: "<task for Qoder>"
---

# Qoder delegation

The user's task is the argument to this skill. Follow the contract in the
`agent-delegate:delegate` skill; Qoder specifics:

- Runner (whole single-line bare Bash command, no `cd`/pipes/`;`/newlines):

  ```bash
  zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w "<cwd>" -l <label> --prompt-file <path>
  ```

- Write the task prompt to a temp file and pass `--prompt-file <path>` (delegate skill steps 4–5);
  never inline a multi-line, backtick or `$` prompt in the shell command.
- Defaults come from the adapter: `-m DeepSeek-Flash -r high -P accept_edits`.
  Override `-m` with a name from `... agent-run -a qoder --list-models`
  (Auto, Fast, Qwen4-Max, Qwen3.8-Max, Qwen3.8-Flash, MiniMax-M4, Step-5,
  DeepSeek-V4-Pro, DeepSeek-Flash, GLM-5.4, GLM-5.3, GLM-5.3-Flash,
  Kimi-K3.1-Pro, MiniMax-M3.1-Flash, MiMo-V2.6-Pro as of 2026-12-21; the
  `--list-models` command is authoritative).
- Before spending, `... agent-run -a qoder --credits` shows the credit history estimate (median/p90);
  `qoderclicn` has no balance command, so remaining Qoder Credits are reported unavailable — say
  remaining is unknown (the Qoder CN app / qoder.cn usage page shows it) instead of inventing a
  number. `--dry-run` prints the resolved command and costs nothing.
- Related follow-up tasks: add `-k <workstream>` to reuse one Qoder session (about 1/25–1/34
  the Credits of a fresh session); `--new-session` starts it over. Keep unrelated tasks on
  different keys. When Qoder's result needs fixes, send the follow-up back to Qoder with the
  same `-k` and concrete evidence instead of editing locally; take over locally only when the
  user asks or for trivial verification/glue.
- Split work into small chunks (for example 1–2 generated images per call) and verify each
  result before the next; state the chunk plan and estimate for large tasks.
- The task prompt must be self-contained (Qoder does not see this conversation):
  state the cwd, goal, files, constraints, acceptance checks, and expected output.
- Small chunks run in the foreground (visible running shell). Long tasks: run the same bare
  command with Bash `run_in_background: true`; progress appears automatically in the conversation
  as an `agent-delegate` row (spinner, elapsed time, model/effort, then final status, duration and
  credits or `credits unreported`), kept in history/resume. No manual `--watch` needed; `--status`
  / `--watch` are optional CLI views. See the delegate contract for details.
- Check `ok`, `is_error`, `error`, `result`, `credits_run`, `credits`, `models`, `session_id`
  in the output and verify any file changes before reporting success. Report `credits_run`
  (this call's cost) against the pre-run estimate; `credits` is the session cumulative total.
- Never run concurrent Qoder calls by default; stagger starts 1–2 s apart.
