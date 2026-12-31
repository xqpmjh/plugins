---
name: session-overseer
description: Inspect, configure or install the session-overseer (监军) watchdog: shows stalled, looping or abnormal Claude Code sessions including subagents, marks a session unattended, and wraps the status line command. Use for /session-overseer:session-overseer, wake proposals, status line installation, or watchdog configuration.
argument-hint: "[status | wake <session> | unattended <session> on|off | config [key=value ...] | install-statusline [--dry-run] [--refresh N] [--set key=value] | install-statusline --uninstall | check]"
---

# Session Overseer (监军)

The plugin's entry point is `${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py`; its implementation lives under `${CLAUDE_PLUGIN_ROOT}/scripts/overseer_lib/` (Python 3 standard library only).

## Status

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" status --json
```

Report each tracked session: id prefix, cwd, phase/classification, context percentage and model/context window from the last statusline probe, active alerts with their evidence, and any stored proposal. An empty list means no session has emitted a hook event or statusline probe since the state directory was created.

## Wake (proposal only)

The default policy is proposal-only. When the user asks to wake a session:

1. Read `status --json` for that session and show the alert evidence and `proposal.message`.
2. Ask the user to confirm; do not send anything before confirmation.
3. If this session has a cross-session messaging tool (`SendMessage`) and the session is listed, send the proposal message; otherwise tell the user to type it in the target terminal.
4. A Stop hook can auto-wake the session on its own only when all of these hold: the session was marked unattended, `wake=true` in config, and the cooldown/backoff/caps allow it.

## Unattended

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" unattended <session-id> on
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" unattended <session-id> off
```

A session started with `OVERSEER_UNATTENDED=1` is also marked unattended at `SessionStart`. Auto-wake still requires `wake=true` in config (`config --set wake=true`). Wake limits and backoff are the `wake_*` keys; show their current values with `overseer.py config`.

## Config

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" config
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" config --set stall_seconds=1200 notify_cooldown_seconds=3600
```

Show the current values before changing them; `config` writes `${OVERSEER_STATE_DIR:-${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer}/config.json`. Environment variables `OVERSEER_<KEY>` override defaults and file values. Notification cooldowns are `notify_critical_cooldown_seconds` for `SEVERITY >= 3` and `notify_cooldown_seconds` for lower-severity kinds; `notify_rearm_seconds` is the minimum gap before a resolved alert that returns is treated as a new episode and notifies again.

## Status line

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" install-statusline --dry-run
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" install-statusline
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" install-statusline --uninstall
```

Installing copies `overseer.py` and `overseer_lib/` to `${CLAUDE_CONFIG_DIR:-~/.claude}/statusline/session-overseer/overseer.py` and the adjacent `overseer_lib/` directory, records the existing `statusLine.command` as the delegate in `${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer/statusline.json` (not in `OVERSEER_STATE_DIR`), backs up `settings.json`, and replaces `statusLine` with the wrapper plus the existing `refreshInterval` (falling back to the `statusline_refresh_seconds` config value). The wrapper runs the delegate with the same stdin, keeps its output, and adds one watchdog line (merged into the extra `CLAUDE_STATUSLINE_EXTRA_ROWS=1` row when the delegate provides one, otherwise appended). The row shows a phase or a short alert label (for example `overseer: stalled`, with `+N` for additional alerts); evidence and proposals stay in notifications and `status`/`check`. When the delegate provides right-hand columns, the wrapper clips the row to the reserved left width with `…` so those columns keep their alignment. Removing restores the delegate command and its refresh interval.

A sandbox may refuse the write under `~/.claude`; if so, report the failed command and let the user run it in their own terminal.

## Check

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" check
```

Runs one silent-timeout evaluation over all tracked sessions without needing the status line; useful from an OS scheduler when the status line wrapper is not installed.
