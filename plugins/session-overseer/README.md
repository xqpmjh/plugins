# Session Overseer（监军）

Watches Claude Code sessions, including subagents, for being stuck, looping or abnormal. By default it only detects, shows one status line row and sends a system notification with a proposed action; a session marked unattended may be woken automatically within strict limits.

## What it detects

| Kind | Signal | Config keys |
| :--- | :--- | :--- |
| `stall` | No hook event and no transcript growth while a turn is working | `stall_seconds`, `tool_stall_seconds` |
| `subagent-stall` | Active subagent transcript (or `.meta.json`) stops growing | `subagent_stall_seconds` |
| `edit-undo` | Same file edited back and forth or with identical edits inside the window | `edit_undo_cycles`, `loop_window_seconds` |
| `grep-spiral` | Identical Grep/Glob pattern repeated inside the window | `grep_repeats`, `loop_window_seconds` |
| `permission-hammer` | Same tool call denied by permission again and again | `permission_hammer`, `loop_window_seconds` |
| `error-cascade` | Consecutive `PostToolUseFailure` results | `error_cascade` |
| `context-cliff` | Status line `context_window.used_percentage` above threshold without a `PostCompact` since | `context_threshold_pct`, `context_hold_seconds` |
| `compact-hang` | `PreCompact` without `PostCompact` | `compact_stall_seconds` |
| `api-error` | Consecutive non-quota `StopFailure` results (quota errors become `waiting-quota`; rule in `_conditions` in `scripts/overseer_lib/detect.py`) | not configurable |
| `watchdog-stale` | Status line probe heartbeat older than the limit while a probe is installed | `self_heartbeat_seconds` |

Default values live only in `DEFAULTS` in `scripts/overseer_lib/constants.py`; run `overseer.py config` to print the effective values, including overrides.

`StopFailure` messages that look like a real usage limit (`rate_limit`, `429`, `usage limit`, `resets at`, …) are classified as waiting-on-quota, not as an anomaly.

## How it works

- `hooks/hooks.json` registers the hook events (the file is the source of truth for the list). Each event is recorded in `<state>/sessions/<session-id>.json`; the hook never blocks a tool call and exits 0 on any failure.
- A hung API request emits no hook event at all. The silent timeout check runs on every status line refresh through the wrapper command (`overseer.py statusline`, installed with `install-statusline`), which reads transcript mtimes (main transcript plus each active subagent transcript) and adds one row under the existing status line output: `overseer: <phase>` in English (`overseer: working`, `idle`, `waiting input`, `waiting quota`, `ended`), an alert label such as `overseer: stalled` (`+N` when other alerts are active), or `监军: …` with `lang=zh`. Alert evidence and proposals stay in notifications and `overseer.py status`/`check`. The wrapper asks the delegate for one extra row with `CLAUDE_STATUSLINE_EXTRA_ROWS=1`, keeps its right-hand columns, and merges the watchdog text into that row's blank left cell (delegates that ignore the variable get the row appended). When the delegate has right-hand columns, the watchdog text is truncated by display cells with `…` to the reserved left width minus one separating cell, so longer text never shifts or wraps the columns. Without the wrapper, run `overseer.py check` from an OS scheduler instead.
- Subagent transcripts are separate files under `<project>/<session-id>/subagents/agent-<agentId>.jsonl`; the main transcript does not contain subagent turns.
- Notifications are deduplicated per kind with a cooldown (`notify_cooldown_seconds`). When `notify` is enabled, hook- and probe-triggered alerts both use the desktop notification backend (`osascript` on macOS, `notify-send` on Linux where available); hook-triggered alerts also return `systemMessage` and an OSC 777 `terminalSequence`.
- Auto-wake is off by default (`wake=false`). It also requires the session to be marked unattended (`OVERSEER_UNATTENDED=1` at start, or `overseer.py unattended <id> on`), and only acts on a `Stop` hook with a `block` decision. Only high-confidence kinds can wake (`subagent-stall`, `compact-hang`, `api-error`, `error-cascade`); loop alerts and `stall` stay proposal-only. Wakes are capped per window, per local day and per alert round, with exponential backoff between wakes; the limits are the `wake_*` keys in `overseer.py config`.

## Install

Install the plugin from the `xqpmjh/plugins` marketplace, then optionally install the status line wrapper:

```text
/plugin install session-overseer@xqpmjh-plugins
/session-overseer:session-overseer install-statusline
```

The wrapper replaces `statusLine` in `settings.json` with its own command and keeps the previous command as its delegate, preserving `refreshInterval`. It backs up `settings.json` first and restores the delegate on `install-statusline --uninstall`. Repository-level deployment checks live in `scripts/plugin-deploy.py` (channel `statusline-wrapper`).

## Configuration

`overseer.py config --set key=value` writes `<state>/config.json`; `OVERSEER_<KEY>` environment variables override it. Environment variables are trusted operator input; `OVERSEER_NOW` and `OVERSEER_NOTIFY_LOG` are test-only and require `OVERSEER_TESTING=1`. Threshold keys: `stall_seconds`, `tool_stall_seconds`, `subagent_stall_seconds`, `loop_window_seconds`, `edit_undo_cycles`, `grep_repeats`, `permission_hammer`, `error_cascade`, `context_threshold_pct`, `context_hold_seconds`, `compact_stall_seconds`, `notify_cooldown_seconds`, `self_heartbeat_seconds`. Other keys: `notify`, `wake`, `lang` (`en` by default, or `zh`), `statusline_line`, `statusline_refresh_seconds` (default `refreshInterval` when `install-statusline` has none to inherit), `wake_window_seconds`, `wake_max_per_window`, `wake_max_per_day`, `wake_max_per_round`, `wake_backoff_base_seconds`, `wake_backoff_max_seconds`.

State directory: `${OVERSEER_STATE_DIR:-${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer}`. Installation metadata is separate: the status line delegate always lives at `${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer/statusline.json`, unaffected by `OVERSEER_STATE_DIR`, because `scripts/plugin_deploy_lib.py` reads it there. State files store event metadata, tool names, hashed tool inputs, search patterns, paths (including raw tool paths and error text), alert evidence and a bounded excerpt of the last user prompt used for wake messages. Each session file carries `schema_version` (defined by `STATE_VERSION` in `scripts/overseer_lib/constants.py`). No network calls and no model calls.

## Limits

- The status line refresh cadence while a request is hung was not verified locally (this environment could not allocate a pty). If the host stops refreshing the status line during a hang, the probe stops too; `watchdog-stale` then reports the probe as stale from the next hook event, and `overseer.py check` from an OS scheduler is the fallback.
- Context-cliff detection needs the status line probe (the hook payload does not carry context usage).
- Auto-wake only fires on `Stop`; it cannot interrupt a turn that is still running.
- Desktop notifications require `osascript` on macOS or `notify-send` on Linux; elsewhere only the status line row and hook JSON output are produced.
