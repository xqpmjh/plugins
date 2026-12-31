# agent-output-formatter

One Claude Code plugin, **agent-output-formatter**. agent-output-formatter adds a session toggle for an evidence-bound output contract, an auto-start switch and an optional HTML sub-mode.

Background material lives in `local/agent-output-formatter/Karpathy-ASD-STE100/` at the repository root (git-ignored, not part of the plugin). agent-output-formatter borrows ideas from the 《中文技术表达规范》 (C01–C24) and carlstack's "中文技術寫作借用 STE". It does **not** implement or claim ASD-STE100 compliance, and it has no sentence-length lint or word lists.

The contract is an untested rule draft until the comparison evaluation in `CLAUDE.md` ("Evaluation gate for the strict layer") has been run.

## Install

agent-output-formatter is listed in this repository's marketplace (`.claude-plugin/marketplace.json`) and is also a skills-directory plugin: any folder under `~/.claude/skills/` with a `.claude-plugin/plugin.json` loads as a plugin in every session. Install it from the marketplace, or link it in:

```
/plugin install agent-output-formatter@xqpmjh-plugins
```

```
ln -s <clone>/plugins/agent-output-formatter ~/.claude/skills/agent-output-formatter
```

On Windows, create a junction instead (run in your own terminal; the sandbox cannot write `~/.claude/skills`):

```
mklink /J %USERPROFILE%\.claude\skills\agent-output-formatter <clone>\plugins\agent-output-formatter
```

Start a new session (or run `/reload-plugins`) so the hooks load. For the skills-directory link install, `claude plugin list` shows `agent-output-formatter@skills-dir`; for the marketplace install it shows `agent-output-formatter@xqpmjh-plugins`. Edits to this directory take effect at the next session start or `/reload-plugins`.

agent-output-formatter touches nothing outside its own folder except its state directory `~/.claude/aof/`, which the hook creates on first `/agent-output-formatter` use.

## Use

| Command | Effect |
| :--- | :--- |
| `/agent-output-formatter` or `/agent-output-formatter on` | Turn agent-output-formatter on for this session and inject the contract |
| `/agent-output-formatter off` | Turn agent-output-formatter off; the hook tells the model the earlier contract no longer applies |
| `/agent-output-formatter status` | Report session state, source, html, auto |
| `/agent-output-formatter auto on` / `/agent-output-formatter auto off` | Auto-start agent-output-formatter in sessions started or cleared from now on (the current session is unchanged) |
| `/agent-output-formatter html on` / `/agent-output-formatter html off` | HTML sub-mode (turns agent-output-formatter on if it was off) |

Arguments are case-insensitive and may be separated by full-width spaces. Only a single-line message consisting solely of the command counts. `/agent-output-formatter` inside a sentence, or as the first line of a multi-line message, is ignored.

## How it works

`bin/aof-hook.sh` is the only component that changes state. It runs for two events:

- **UserPromptSubmit.** It parses the raw `/agent-output-formatter …` text before the skill expands and writes the state. It then injects the result: a one-line state summary, plus the contract when agent-output-formatter turns on. Ordinary prompts get no injection.
- **SessionStart.** On startup, clear or fork it applies auto-start. On compact it re-injects the contract. On resume it applies auto-start only when the session has no state file yet and auto is on; otherwise it injects nothing, because the contract is already in the transcript.

The skill body only asks the model to report the hook's `[agent-output-formatter]` block. If that block is missing, the model must say the toggle failed rather than claim a state.

State lives in `~/.claude/aof/`:
- `config` holds `auto=on|off`.
- `sessions/<session_id>` holds `state`, `source` and `html`. Every prompt refreshes the file's mtime. At session start, files idle for more than 14 days are deleted; the starting session's own file is never deleted.

Hooks run outside the Bash sandbox, and `~/.claude/aof/` is not in the sandbox write allowlist, so the model cannot flip the switch from sandboxed Bash. The Edit/Write tools are governed by permissions, not the sandbox. To block those too, add `Edit(~/.claude/aof/**)` and `Write(~/.claude/aof/**)` deny rules. Forging state only toggles formatting rules.

Environment variables:
- `AOF_DISABLE=1` turns the hook off entirely. Use it for `claude -p` evaluations and automation.
- `AOF_DEBUG=1` logs decisions to `~/.claude/aof/debug.log`.
- `AOF_HOME` overrides the state directory.

The HTML sub-mode writes self-contained pages from `templates/page.html` to `/tmp/claude/aof/pages/` and prints the path. The sandbox blocks `open`, so open the page yourself.

## Known gaps

- `/clear`, `/branch` and `--fork-session` start a new session_id. Manual agent-output-formatter state does not carry over; auto-start does.
- Subagents do not receive the contract. The main loop applies it when relaying their output.
- Symlinked plugin folders under `~/.claude/skills/` load as `@skills-dir` plugins (observed 2026-12-28 with `sensitive-info-guard` in the same repository; this plugin itself has not been installed or exercised in a live session).
- Not yet verified in a real session:
  - that the hook's `prompt` field holds the raw `/agent-output-formatter …` text;
  - that the model does not treat the injected text as prompt injection;
  - that `/agent-output-formatter` works in plan mode.

## Test

```
bash tests/run.sh
```

The suite covers command matching, the SessionStart transitions, malformed session IDs, missing `jq`, `AOF_DISABLE`, size limits, 14-day cleanup (including that active and resuming sessions keep their state), sed-special characters in the plugin path, missing rule files, long prompts, non-zero exit codes and empty or garbage stdin. It uses a temporary `AOF_HOME`.

## Uninstall

```
/plugin uninstall agent-output-formatter@xqpmjh-plugins
trash ~/.claude/skills/agent-output-formatter
```

The `/plugin uninstall` line removes the marketplace install; the `trash` line removes the skills-directory link (on Windows remove the junction with `rmdir` or Explorer). Together they remove the hook and the skill. Nothing reads or writes `~/.claude/aof/` afterwards, and it keeps your auto setting if you link agent-output-formatter back in. To remove every trace, also run `trash ~/.claude/aof`.
