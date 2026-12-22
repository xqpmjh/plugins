---
name: delegate
description: Delegate a self-contained task to a local external agent CLI through agent-delegate, using that agent's own quota. v0.1 adapter is Qoder (Qoder CN CLI, its own Credits). Use when the user asks to hand a task to Qoder or another local agent, use another agent's credits/quota, run work in parallel with another agent, or get an independent implementation or second opinion from a different agent. Not for ordinary tasks this session should do itself.
---

# Delegate

One runner handles every external agent: `~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run`.
Each run is synchronous, returns one JSON object, and appends the same record to
`~/Codes/xqpmjh/plugins/plugins/agent-delegate/state/runs.jsonl` (git-ignored).

## When to use

- The user names Qoder / Qoder CN / 千问办公额度 / another local agent, or asks to outsource,
  parallelize, or get a second agent's implementation or review.
- The task is self-contained and worth spending the other agent's quota.

Do not delegate ordinary work this session can finish itself.

## Flow

1. Pick the adapter: `zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run --list-agents`.
   v0.1 has `qoder` (default model `DeepSeek-Flash`, effort `high`, permission `accept_edits`).
   Current models: `... agent-run -a qoder --list-models`.
2. Write a self-contained prompt for the delegated agent — it cannot see this conversation.
   Include cwd, goal, files to touch, constraints, acceptance criteria, and the output format.
3. Call the runner. The command must be the entire Bash command — no `cd` prefix, no pipes, no `;`
   — otherwise the sandbox exclusion does not match and qoderclicn cannot open its login store:

   ```bash
   zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run -a qoder -w <dir> -l <label> -- "<prompt>"
   ```

   Options: `-m MODEL`, `-r low|medium|high|xhigh|max`, `-P accept_edits|dont_ask`,
   `-k SESSION_KEY` (reuse a named agent session), `--new-session`, `-t MAX_TURNS`,
   `-l LABEL`, `--dry-run` (prints the resolved command, spends nothing).
   For a long task use Bash `run_in_background: true` on the same bare command; its completion
   notification arrives on its own — do not poll.
4. Follow-up tasks in the same workstream: reuse the session with the same `-k <key>`
   (first call creates the session; later calls resume it and cost far fewer Credits —
   measured 0.046–0.062 vs 1.556 Credits fresh on Qoder CN). Session history carries over,
   so use a distinct key per workstream; do not reuse a key for unrelated tasks, and pass
   `--new-session` to start that key over.
5. Read the JSON result: `ok`, `is_error`, `error`, `result`, `credits_run`, `credits`,
   `usage_source`, `models`, `session_id`, `resumed`, `duration_ms`. `credits` is the
   adapter-reported amount (session-cumulative for Qoder); `credits_run` is this call's
   incremental cost. `ok:false` exits 1; report the error as-is.
6. Verify real effects (files changed, commands run) before telling the user the task is done —
   a `result` string is the agent's claim, not proof.
7. Report: agent, model, what changed, `credits_run` spent, and any unverified part.

## Budget and safety

- Credits belong to the adapter's own account. qoder uses Qoder CN Credits (current trial plan
  shows 300 Credits on qoder.cn). Sum recent spend before large batches:

  ```bash
  python3 -I -c "import json; print(sum(r['credits_run'] if r.get('credits_run') is not None else (0 if r.get('credits_scope') == 'session' else (r.get('credits') or 0)) for r in map(json.loads, open('$HOME/Codes/xqpmjh/plugins/plugins/agent-delegate/state/runs.jsonl'))))"
  ```

- Prompts leave the machine to the agent's cloud; `state/runs.jsonl` keeps metadata only
  by default (credits, model, ok, duration), not prompt or result text. Never put
  credentials or secrets in a prompt.
- External agent APIs are rate-limited: run Qoder calls one at a time by default and leave
  1–2 s between starts; do not fan out concurrent Qoder calls without user approval.
- Permission modes are allowlisted by the adapter: `accept_edits` (default, in-cwd edits,
  shell denied) and `dont_ask` (read-only Q&A). The runner rejects any other value.
