---
name: delegate
description: Delegate a self-contained task to a local external agent CLI through agent-delegate, using that agent's own quota. Adapters: Qoder CN CLI (Qoder Credits), DSH headless with the vendored QwenWork Connect plugin (千问办公 credits), the official Doubao CLI (豆包工作), WorkBuddy through the CodeBuddy CLI (codebuddy), and OpenCode CLI (opencode). Use when the user asks to hand a task to Qoder, DSH, QwenWork/千问办公, 豆包工作/Doubao, WorkBuddy/CodeBuddy, OpenCode, or another local agent, use another agent's credits/quota, run work in parallel with another agent, or get an independent implementation or second opinion from a different agent. Not for ordinary tasks this session should do itself.
---

# Delegate

One runner handles every external agent at the stable checkout path shown in the examples below.
Each run is synchronous, returns one JSON object, and appends the same record to
the plugin's git-ignored `state/runs.jsonl` in that checkout.

## When to use

- The user names Qoder / Qoder CN, DSH, QwenWork / 千问办公额度, 豆包工作 / Doubao, WorkBuddy / CodeBuddy CLI, OpenCode, or another local agent, or asks to
  outsource, parallelize, or get a second agent's implementation or review.
- The task is self-contained and worth spending the other agent's quota.

Do not delegate ordinary work this session can finish itself.

## Flow

1. Pick the adapter: `zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --list-agents`.
   - When the user did not name an agent, pass `-a auto`. The runner considers installed adapters, picks
     the one with the highest known remaining balance, otherwise the least recently used one, and logs
     `requested_agent: "auto"` plus `selection_reason`. Tell the user which agent was picked and why.
     The CLI default (no `-a`) remains `qoder`.
   - `qoder`: Qoder CN CLI; run `... agent-run --list-agents` for model, effort and permission defaults.
   - `dsh`: DeepSeek Harness headless + vendored QwenWork Connect (千问办公 credits); model/provider
     comes from the DSH headless profile; permissions `read-only|workspace-write`. Run
     `... agent-run -a dsh --list-models` to list QwenWork model IDs available to the logged-in
     credential file. The DSH/QwenWork setup steps are in the plugin README.
   - `doubao`: official Doubao CLI (`doubao`) in headless `-p` mode (豆包工作); run
     `... agent-run --list-agents` for model, effort and permission defaults (actions
     needing approval are denied/refused because headless has no approval channel). Run
     `... agent-run -a doubao --list-models` to list the account's models and efforts. The Doubao
     setup steps are in the plugin README.
   - `workbuddy`: CodeBuddy CLI (`codebuddy`) headless `-p` mode for WorkBuddy; run
     `... agent-run --list-agents` for model, effort and permission defaults. Prefer
     the latest free hy-series model offered by `... --list-models` when available; otherwise
     obey the user's named model. The WorkBuddy setup steps and the `CODEBUDDY_BASE_URL`
     CN-stability note are in the plugin README.
   - `opencode`: OpenCode CLI (`opencode`) headless `run --format json` mode; run
     `... agent-run --list-agents` for the model and permission defaults. `--list-models`
     lists the configured provider's models; `-m provider/model#variant` selects one.
     `plan` is the default permission and denies the edit tool outside `~/.opencode/plan/*`
     (its permission config does not deny shell); pass `-P build` or `-P auto` only when
     the task needs edits/shell (or the user asks). `opencode` was runner-smoked on
     2026-12-29; see the plugin README.
   Current Qoder models: `... agent-run -a qoder --list-models`.
2. Check credits before spending: `... agent-run -a <agent> --credits` (or `-a auto --credits` for every
   adapter; add `--json` for parsed output). It reports the adapter's balance when one is readable, the
   recorded `credits_run` history, and an estimate (median/p90) for the next run.
   - `dsh` queries the live QwenWork balance; report the remaining credits and whether they cover the
     estimate.
   - `qoder`, `doubao`, `workbuddy` and `opencode` CLIs have no balance command; their output says
     `balance: unavailable`. Do not invent a number: say remaining is unknown (Qoder CN shows it in
     the app / qoder.cn usage page; the DoubaoWork desktop app shows the same account's quota in its
     UI; the CodeBuddy/WorkBuddy app or account page shows remaining WorkBuddy credits; OpenCode's
     configured provider console shows remaining quota/credits), and rely on the history estimate.
     When history has no reported credits (`samples: 0`), say the estimate is unknown. `workbuddy`
     reports per-run credits (`usage_source: "reported"`, `credits_scope: "run"`): check the result's
     reported credits and do not assume a model is free. `opencode` reports `credits: null` and
     `usage_source: "unknown"` (no credits field); it may carry numeric `cost_usd` from
     `step_finish.part.cost` (summed per run), which is not a credit amount.
3. Split the work into small, independently verifiable chunks — one chunk per call. For example,
   generating 10 images means 10 calls (or small groups of 1–2), not one call asking for 10: verify each
   chunk, reuse `-k` for the next, and if credits run out or a call fails the finished chunks remain.
   For a large task, state the chunk plan and per-chunk estimate before launching the first call.
4. Write a self-contained prompt for the delegated agent — it cannot see this conversation.
   Include cwd, goal, files to touch, constraints (including any known obstacle), acceptance
   criteria, and the output format. Once delegation is chosen, do not pre-solve or pre-fetch
   the task in this session; launch promptly.
   Write the prompt to a temp file (for example under `$TMPDIR`, via the Write tool or a quoted
   heredoc `<<'EOF'` in a separate command), then pass `--prompt-file <path>`. Never place the
   prompt in a shell argument: in double quotes backticks, `$` or quotes are expanded and corrupt
   the prompt, and a multi-line prompt — even single-quoted — puts newlines into the command and
   breaks the sandbox exemption so the run fails unlogged inside Claude Code.
5. Call the runner. The command must be the entire single-line Bash command — no `cd` prefix, no
   pipes, no `;`, no embedded newlines — otherwise the sandbox exclusion does not match and the
   selected CLI cannot access its login store or `~/.dsh` state:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a auto -w <dir> -l <label> --prompt-file <path>
   ```

   Options: `-m MODEL`, `-r EFFORT` (adapter/model-dependent; `doubao` accepts `none|minimal|low|medium|high|xhigh|max`; see `--list-models`), `-P PERMISSION_MODE`,
   `-k SESSION_KEY` (reuse a named agent session), `--new-session`, `-t MAX_TURNS`,
   `-l LABEL`, `--prompt-file PATH`, `--dry-run` (prints the resolved command, spends nothing).
   `qoder` accepts `-m/-r/-t`; `dsh` rejects `-m/-r/-t` (select the model in the DSH headless
   profile); `doubao` accepts `-m/-r` and rejects `-t`; `workbuddy` accepts `-m/-r/-t`;
   `opencode` accepts `-m provider/model#variant` and rejects `-r/-t`.
   Each adapter enforces an allowlist for `-P`; run `... agent-run --list-agents` for current
   defaults and see the plugin README for accepted modes. This skill uses only the default
   permission mode for `doubao` and `opencode` (`plan` denies the edit tool outside
   `~/.opencode/plan/*`, but does not deny shell), and non-`always_allow`
   modes for `workbuddy`, unless the user explicitly requests broader access (`always_allow`
   for `workbuddy`; `build`/`auto` for `opencode`).

   Progress: small chunks expected to finish within a couple of minutes run in the foreground (the
   Bash call shows a running shell; raise the Bash timeout up to 600000 ms when needed). For a long
   task use Bash `run_in_background: true` on the same bare command and report the label, agent and
   estimate. Progress then appears automatically in the conversation as an `agent-delegate` row
   (spinner, agent, label, elapsed time, model/effort while running; final status, duration and
   credits or `credits unreported` when done); it scrolls with the chat and stays visible in
   history/resume. No manual `--watch` command is needed; `--status` / `--watch` remain optional
   CLI views for details (the runner also writes heartbeat lines to stderr and updates the live
   record every 5 seconds).
6. Follow-up tasks in the same workstream: reuse the session with the same `-k <key>`
   (first call creates the session; later calls resume it and cost far fewer Credits —
   measured 2026-12-22: 0.046–0.062 vs 1.556 Credits fresh on Qoder CN). Session history carries over,
   so use a distinct key per workstream; do not reuse a key for unrelated tasks, and pass
   `--new-session` to start that key over. For `dsh`, `doubao`, `workbuddy` and `opencode`, keep the same `-w` cwd when resuming.
   When a delegated result needs fixes or more work, send the follow-up back to the same agent with
   the same `-k` and concrete evidence (file, symptom, expected vs actual, failing check) instead of
   editing locally. Take over locally only when the user asks to, for trivial verification/glue
   (running checks, moving files, committing), or when the delegate is unavailable after an error.
   Unless the user limited the scope, "delegate this task" covers follow-up fixes for that workstream.
7. Read the JSON result: `ok`, `is_error`, `error`, `result`, `credits_run`, `credits`,
   `usage_source`, `models`, `session_id`, `resumed`, `duration_ms`, and when auto selected,
   `requested_agent` and `selection_reason`. `credits` is the adapter-reported amount
   (session-cumulative for Qoder; per-run for WorkBuddy); `credits_run` is this call's incremental
   cost. `dsh`, `doubao` and `opencode` currently report `usage_source: "unknown"` and `credits: null` (their
   headless outputs do not include credits; `opencode` may record numeric `cost_usd`; `models`
   is `[]` on the observed stream (any `modelID`/`model` field is collected)); `workbuddy`
   reports `usage_source: "reported"` when
   the CLI result carries `providerData.rawUsage.credit` (including 0 for the free hy model), and
   the adapter excludes prior session history on resumed runs from `credits`/`models`. Do not
   invent a credit amount. `ok:false` exits 1; report the error as-is.
   For a background task, the task output file ends with the harness footer `[exited with code N]`;
   parse the first JSON object with `json.JSONDecoder().raw_decode` rather than `json.loads` on the
   whole file, and print the metadata and result in one command.
8. Verify real effects only when the task was allowed or expected to produce them: file changes
   for `workspace-write`/`accept_edits` tasks or requested output files. A read-only research
   task needs no `git status` check; in a repo shared with other sessions, compare modification
   times with the launch time rather than treating every modified file as the delegated agent's.
   A `result` string is the agent's claim, not proof.
9. Report: agent (and why, when auto selected), model (when known), what changed, `credits_run`
   spent against the pre-run estimate (or that credits are unreported), remaining balance when
   known, and any unverified part.

## Budget and safety

- Credits belong to the adapter's own account. qoder uses Qoder CN Credits; dsh uses the logged-in
  千问办公 account's credits (live balance via `--credits`); doubao uses the logged-in Doubao
  account's quota; workbuddy uses the logged-in WorkBuddy/CodeBuddy account's credits (reported
  per run from the CLI result); opencode uses its configured provider or the free `opencode/*-free`
  models (no credits field; `cost_usd` from the JSONL stream when present). Check `agent-run -a <agent> --credits` before large or repeated
  batches and report the balance/estimate before starting.
- Every run that reaches the runner appends exactly one record to `state/runs.jsonl`, including
  failures. If stderr warns `cannot write state log`, the command shape broke the sandbox exemption
  (see step 5) — stop and fix the command instead of continuing; do not rely on the unlogged result.
- Prompts leave the machine to the agent's cloud; `state/runs.jsonl` keeps metadata only
  by default (credits, model, ok, duration), not prompt or result text. Never put
  credentials or secrets in a prompt.
- External agent APIs are rate-limited: run Qoder, QwenWork/DSH, Doubao, WorkBuddy and OpenCode calls one at a
  time by default and leave 1–2 s between starts; do not fan out concurrent calls without user
  approval. Doubao CLI uses a shared background service per account, so concurrent instances can
  collide on its lock. For `workbuddy`, concurrent `codebuddy` CLI processes (including a live TUI)
  share a rotating refresh token and can desynchronize; a 401 can also revoke the shared session and
  log out the WorkBuddy desktop app. The WorkBuddy desktop app itself may stay open.
- Permission modes are allowlisted by the adapter: `qoder` accepts `accept_edits` (default,
  in-cwd edits, shell denied) and `dont_ask` (read-only Q&A); `dsh` accepts `read-only` and
  `workspace-write` (default; passed with `--approval-policy never`, so actions needing manual
  approval are refused); `doubao` uses `ask_risky` (default; actions needing approval are
  denied/refused because headless has no approval channel); `workbuddy` accepts `dont_ask`
  (default), `accept_edits`, and explicit `always_allow`; `opencode` accepts `plan` (default,
  `--agent plan`, denies the edit tool outside `~/.opencode/plan/*`; shell is not denied),
  `build` (`--agent build`, edits/shell allowed), and `auto`
  (`--agent build --auto`, auto-approves non-denied permissions). The runner enforces each adapter's
  permission allowlist; this skill uses only `ask_risky` for `doubao`, `plan` for `opencode`, and
  `dont_ask`/`accept_edits` for `workbuddy` unless the user explicitly requests broader access.
