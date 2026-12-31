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
| `context-cliff` | Status line `context_window.used_percentage` at/above `context_threshold_pct` for `context_hold_seconds` without a `PostCompact` since | `context_threshold_pct`, `context_hold_seconds` |
| `context-critical` | A probe at/above `context_critical_pct`, or `context_pressure_probes` consecutive probes at/above `context_pressure_pct`; suppressed during compaction and until a fresh probe after `PostCompact` | `context_critical_pct`, `context_pressure_pct`, `context_pressure_probes` |
| `compacting` | `PreCompact` is open and either `trigger` is `auto` or the pre-compaction context was at/above `context_threshold_pct`; ends at `PostCompact`, a new prompt, session end, or `compact_stall_seconds` | `context_threshold_pct`, `compact_stall_seconds` |
| `compact-hang` | `PreCompact` without `PostCompact` after `compact_stall_seconds` | `compact_stall_seconds` |
| `api-error` | Consecutive non-quota `StopFailure` results (quota errors become `waiting-quota`; rule in `_conditions` in `scripts/overseer_lib/detect.py`) | not configurable |
| `watchdog-stale` | Status line probe heartbeat older than the limit while a probe is installed | `self_heartbeat_seconds` |

Default values live only in `DEFAULTS` in `scripts/overseer_lib/constants.py`; run `overseer.py config` to print the effective values, including overrides.

`StopFailure` messages that look like a real usage limit (`rate_limit`, `429`, `usage limit`, `resets at`, …) are classified as waiting-on-quota, not as an anomaly.

## How it works

- `hooks/hooks.json` registers the hook events (the file is the source of truth for the list). Each event is recorded in `<state>/sessions/<session-id>.json`; the hook never blocks a tool call and exits 0 on any failure.
- A hung API request emits no hook event at all. The silent timeout check runs on every status line refresh through the wrapper command (`overseer.py statusline`, installed with `install-statusline`), which reads transcript mtimes (main transcript plus each active subagent transcript) and adds one row under the existing status line output: `overseer: <phase>` in English (`overseer: working`, `idle`, `waiting input`, `waiting quota`, `ended`), an alert label such as `overseer: stalled` (`+N` when other alerts are active), or `监军: …` with `lang=zh`. Alert evidence and proposals stay in notifications and `overseer.py status`/`check`. The wrapper asks the delegate for one extra row with `CLAUDE_STATUSLINE_EXTRA_ROWS=1`, keeps its right-hand columns, and merges the watchdog text into that row's blank left cell (delegates that ignore the variable get the row appended). When the delegate has right-hand columns, the watchdog text is truncated by display cells with `…` to the reserved left width minus one separating cell, so longer text never shifts or wraps the columns. Without the wrapper, run `overseer.py check` from an OS scheduler instead.
- Each status line probe records the current `model_id`, `context_window_size` and context timestamp; a model or window change appends an entry to `model_events` and restarts the slow context hold timer. `overseer.py status --json` exposes the current model ID and window size.
- Subagent transcripts are separate files under `<project>/<session-id>/subagents/agent-<agentId>.jsonl`; the main transcript does not contain subagent turns.
- Notifications are deduplicated per kind with a severity-tiered cooldown: alerts with `SEVERITY >= 3` use `notify_critical_cooldown_seconds` (default 300s), and lower-severity alerts use `notify_cooldown_seconds` (default 1800s). A resolved alert that returns after `notify_rearm_seconds` (default 60s) is treated as a new episode and notifies immediately; faster flapping stays suppressed. When several new alerts become due in one evaluation, `hook` returns all of them in severity order in `systemMessage` and concatenates their `terminalSequence` notifications. When `notify` is enabled, probe-triggered alerts use the desktop notification backend (`osascript` on macOS, `notify-send` on Linux where available) and have no terminal channel. Hook-triggered alerts also return `systemMessage` and a terminal-notification `terminalSequence`: in iTerm2 (`LC_TERMINAL=iTerm2` or `TERM_PROGRAM=iTerm.app`) the hook sends OSC 9 and skips the desktop backend; other terminals send OSC 777 in addition to the desktop notification.
- Auto-wake is off by default (`wake=false`). It also requires the session to be marked unattended (`OVERSEER_UNATTENDED=1` at start, or `overseer.py unattended <id> on`), and only acts on a `Stop` hook with a `block` decision. Only high-confidence kinds can wake (`subagent-stall`, `compact-hang`, `api-error`, `error-cascade`); loop alerts and `stall` stay proposal-only. Wakes are capped per window, per local day and per alert round, with exponential backoff between wakes; the limits are the `wake_*` keys in `overseer.py config`.

## Install

Install the plugin from the `xqpmjh/plugins` marketplace, then optionally install the status line wrapper:

```text
/plugin install session-overseer@xqpmjh-plugins
/session-overseer:session-overseer install-statusline
```

The wrapper replaces `statusLine` in `settings.json` with its own command and keeps the previous command as its delegate, preserving `refreshInterval`. It backs up `settings.json` first and restores the delegate on `install-statusline --uninstall`. Repository-level deployment checks live in `scripts/plugin-deploy.py` (channel `statusline-wrapper`).

## Configuration

`overseer.py config --set key=value` writes `<state>/config.json`; `OVERSEER_<KEY>` environment variables override it. Environment variables are trusted operator input; `OVERSEER_NOW` and `OVERSEER_NOTIFY_LOG` are test-only and require `OVERSEER_TESTING=1`. Threshold keys: `stall_seconds`, `tool_stall_seconds`, `subagent_stall_seconds`, `loop_window_seconds`, `edit_undo_cycles`, `grep_repeats`, `permission_hammer`, `error_cascade`, `context_threshold_pct`, `context_hold_seconds`, `context_critical_pct`, `context_pressure_pct`, `context_pressure_probes`, `compact_stall_seconds`, `notify_cooldown_seconds`, `notify_critical_cooldown_seconds`, `notify_rearm_seconds`, `self_heartbeat_seconds`. Other keys: `notify`, `wake`, `lang` (`en` by default, or `zh`), `statusline_line`, `statusline_refresh_seconds` (default `refreshInterval` when `install-statusline` has none to inherit), `wake_window_seconds`, `wake_max_per_window`, `wake_max_per_day`, `wake_max_per_round`, `wake_backoff_base_seconds`, `wake_backoff_max_seconds`.

State directory: `${OVERSEER_STATE_DIR:-${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer}`. Installation metadata is separate: the status line delegate always lives at `${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer/statusline.json`, unaffected by `OVERSEER_STATE_DIR`, because `scripts/plugin_deploy_lib.py` reads it there. State files store event metadata, tool names, hashed tool inputs, search patterns, paths (including raw tool paths and error text), alert evidence and a bounded excerpt of the last user prompt used for wake messages. Each session file carries `schema_version` (defined by `STATE_VERSION` in `scripts/overseer_lib/constants.py`). No network calls and no model calls.

## Limits

- The status line refresh cadence while a request is hung was not verified locally (this environment could not allocate a pty). If the host stops refreshing the status line during a hang, the probe stops too; `watchdog-stale` then reports the probe as stale from the next hook event, and `overseer.py check` from an OS scheduler is the fallback.
- Context-cliff and context-critical detection need the status line probe (the hook payload does not carry context usage). `compacting` and `compact-hang` come from `PreCompact`/`PostCompact`.
- Auto-wake only fires on `Stop`; it cannot interrupt a turn that is still running.
- Desktop notifications require `osascript` on macOS or `notify-send` on Linux; elsewhere only the status line row and hook JSON output are produced.
- Terminal notifications depend on the terminal supporting the escape sequence and Claude Code forwarding `terminalSequence`. iTerm2 uses OSC 9; inside tmux, `allow-passthrough` must be enabled. In iTerm2, hook alerts skip the desktop backend, so if OSC 9 is not delivered only the hook `systemMessage` remains; probe alerts still use the desktop backend. There is no delivery acknowledgement: an active alert is retried at its severity cooldown, and a resolved alert that returns after `notify_rearm_seconds` notifies again. Live iTerm2 and tmux rendering/click behavior is not verified by the test suite.
