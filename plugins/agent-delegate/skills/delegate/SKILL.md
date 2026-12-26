---
name: delegate
description: Delegate a self-contained task to a local external agent CLI through agent-delegate, using that agent's own quota. Adapters: Qoder CN CLI (Qoder Credits), DSH headless with the vendored QwenWork Connect plugin (千问办公 credits), and the official Doubao CLI (豆包工作). Use when the user asks to hand a task to Qoder, DSH, QwenWork/千问办公, 豆包工作/Doubao or another local agent, use another agent's credits/quota, run work in parallel with another agent, or get an independent implementation or second opinion from a different agent. Not for ordinary tasks this session should do itself.
---

# Delegate

One runner handles every external agent: `~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run`.
Each run is synchronous, returns one JSON object, and appends the same record to
`~/Codes/xqpmjh/plugins/plugins/agent-delegate/state/runs.jsonl` (git-ignored).

## When to use

- The user names Qoder / Qoder CN, DSH, QwenWork / 千问办公额度, 豆包工作 / Doubao, or another local agent, or asks to
  outsource, parallelize, or get a second agent's implementation or review.
- The task is self-contained and worth spending the other agent's quota.

Do not delegate ordinary work this session can finish itself.

## Flow

1. Pick the adapter: `zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --list-agents`.
   - `qoder` (default): Qoder CN CLI; defaults `DeepSeek-Flash`, effort `high`, permission `accept_edits`.
   - `dsh`: DeepSeek Harness headless + vendored QwenWork Connect (千问办公 credits); model/provider
     comes from the DSH headless profile; permissions `read-only|workspace-write`. Run
     `... agent-run -a dsh --list-models` to list QwenWork model IDs available to the logged-in
     credential file. The DSH/QwenWork setup steps are in the plugin README.
   - `doubao`: official Doubao CLI (`doubao`) in headless `-p` mode (豆包工作); defaults to
     DeepSeek V4.1 Flash (`person-deepseek-v4-1-flash-261017`) and effort `high`; permissions
     `ask_risky|always_allow` (default `ask_risky`; `always_allow` needs explicit
     `-P always_allow`). Run `... agent-run -a doubao --list-models` to list the account's models
     and efforts. The Doubao setup steps are in the plugin README.
   Current Qoder models: `... agent-run -a qoder --list-models`.
2. Write a self-contained prompt for the delegated agent — it cannot see this conversation.
   Include cwd, goal, files to touch, constraints (including any known obstacle), acceptance
   criteria, and the output format. Once delegation is chosen, do not pre-solve or pre-fetch
   the task in this session; launch promptly.
3. Call the runner. The command must be the entire Bash command — no `cd` prefix, no pipes, no `;`
   — otherwise the sandbox exclusion does not match and the selected CLI cannot access its login
   store or `~/.dsh` state:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w <dir> -l <label> -- "<prompt>"
   ```

   Options: `-m MODEL`, `-r low|medium|high|xhigh|max`, `-P PERMISSION_MODE`,
   `-k SESSION_KEY` (reuse a named agent session), `--new-session`, `-t MAX_TURNS`,
   `-l LABEL`, `--dry-run` (prints the resolved command, spends nothing).
   `qoder` allows `accept_edits|dont_ask` and `-m/-r/-t`; `dsh` allows `read-only|workspace-write`
   and rejects `-m/-r/-t` (select the model in the DSH headless profile); `doubao` allows
   `ask_risky|always_allow`, accepts `-m/-r`, and rejects `-t`.
   For a long task use Bash `run_in_background: true` on the same bare command; do not poll.
   Tell the user at launch that it runs in the background and the result will follow when it
   completes.
4. Follow-up tasks in the same workstream: reuse the session with the same `-k <key>`
   (first call creates the session; later calls resume it and cost far fewer Credits —
   measured 2026-12-22: 0.046–0.062 vs 1.556 Credits fresh on Qoder CN). Session history carries over,
   so use a distinct key per workstream; do not reuse a key for unrelated tasks, and pass
   `--new-session` to start that key over. For `dsh`, keep the same `-w` cwd when resuming; for
   `doubao`, keep the same `-w` cwd as well.
5. Read the JSON result: `ok`, `is_error`, `error`, `result`, `credits_run`, `credits`,
   `usage_source`, `models`, `session_id`, `resumed`, `duration_ms`. `credits` is the
   adapter-reported amount (session-cumulative for Qoder); `credits_run` is this call's
   incremental cost. `dsh` and `doubao` currently report `usage_source: "unknown"` and
   `credits: null` (their headless outputs do not include credits); do not invent a credit amount.
   `ok:false` exits 1; report the error as-is. For a background task, the task output file ends
   with the harness footer `[exited with code N]`; parse the first JSON object with
   `json.JSONDecoder().raw_decode` rather than `json.loads` on the whole file, and print the
   metadata and result in one command.
6. Verify real effects only when the task was allowed or expected to produce them: file changes
   for `workspace-write`/`accept_edits` tasks or requested output files. A read-only research
   task needs no `git status` check; in a repo shared with other sessions, compare modification
   times with the launch time rather than treating every modified file as the delegated agent's.
   A `result` string is the agent's claim, not proof.
7. Report: agent, model (when known), what changed, `credits_run` spent (or that credits are
   unreported), and any unverified part.

## Budget and safety

- Credits belong to the adapter's own account. qoder uses Qoder CN Credits (current trial plan
  shows 300 Credits on qoder.cn); dsh uses the logged-in 千问办公 account's credits; doubao uses
  the logged-in Doubao account's quota. Sum recent
  spend before large batches:

  ```bash
  python3 -I -c "import json; print(sum(r['credits_run'] if r.get('credits_run') is not None else (0 if r.get('credits_scope') == 'session' else (r.get('credits') or 0)) for r in map(json.loads, open('$HOME/Codes/xqpmjh/plugins/plugins/agent-delegate/state/runs.jsonl'))))"
  ```

- Prompts leave the machine to the agent's cloud; `state/runs.jsonl` keeps metadata only
  by default (credits, model, ok, duration), not prompt or result text. Never put
  credentials or secrets in a prompt.
- External agent APIs are rate-limited: run Qoder, QwenWork/DSH and Doubao calls one at a time by
  default and leave 1–2 s between starts; do not fan out concurrent calls without user approval.
  Doubao CLI uses a shared background service per account, so concurrent instances can collide on
  its lock.
- Permission modes are allowlisted by the adapter: `qoder` accepts `accept_edits` (default,
  in-cwd edits, shell denied) and `dont_ask` (read-only Q&A); `dsh` accepts `read-only` and
  `workspace-write` (default; passed with `--approval-policy never`, so actions needing manual
  approval are refused); `doubao` accepts `ask_risky` (default; actions needing approval are
  denied/refused because headless has no approval channel) and `always_allow` only when passed
  explicitly. The runner rejects any other value.
