# CLAUDE.md

## What this is

One Claude Code plugin, **session-overseer** (监军), at `plugins/session-overseer/` in the `xqpmjh/plugins` monorepo. It watches Claude Code sessions including subagents for stalls, loops, context cliffs, hung compaction and repeated API errors. Repository-level rules live in the root `CLAUDE.md`.

## Commands

```
bash tests/run.sh                      # syntax check + unittest suite
python3 scripts/overseer.py --help
claude plugin validate .               # non-strict; warns about this file
python3 ../../scripts/check-marketplace-sync.py
python3 -I ../../scripts/test_plugin_deploy.py
```

Tests run the script as a subprocess in a temporary directory with `OVERSEER_STATE_DIR`, `CLAUDE_CONFIG_DIR`, `OVERSEER_NOW`, `OVERSEER_NOTIFY_LOG`, `OVERSEER_TESTING=1` and `OVERSEER_NOTIFY_DISABLE=1` set (`OVERSEER_STATE_DIR`/`CLAUDE_CONFIG_DIR` are directory paths; `OVERSEER_NOW` is a timestamp), so they never touch the real `~/.claude`.

## Architecture

- `scripts/overseer.py` — thin CLI entry point for the stdlib-only `scripts/overseer_lib/` package (`constants.py`, `store.py`, `detect.py`, `hooks.py`, `commands.py`, `installer.py`, `notify.py`). Subcommands: `hook`, `statusline`, `check`, `install-statusline`, `status`, `unattended`, `config`. `install-statusline` copies the entry and package to `<config>/statusline/session-overseer/overseer.py` and `overseer_lib/`, using a 0700 runtime tree and atomic file replacement.
- `hooks/hooks.json` — 14 command hooks, all `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/overseer.py" hook`, timeout 10.
- `skills/session-overseer/SKILL.md` — operator commands for `/session-overseer:session-overseer`.
- State: `<state>/sessions/<id>.json` (`schema_version` = `STATE_VERSION`), `<state>/heartbeat.json`, `<state>/config.json`; default state dir `${OVERSEER_STATE_DIR:-${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer}`. Install metadata (`statusline.json`) lives at `${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer/statusline.json` via `delegate_path()` and ignores `OVERSEER_STATE_DIR`.

## Invariants

- **Hooks never break the session.** `hook` catches every exception and exits 0 without stdout; malformed stdin exits 0 silent. Only `Stop` can return `{"decision":"block"}`.
- **Notification and wake are separate switches.** `notify` (default true) controls alerts; `wake` (default false) plus per-session `unattended` plus `Stop` event are all required before any block decision, and only `WAKE_KINDS` (high-confidence kinds) are eligible. Limits and backoff come from the `wake_*` keys in `DEFAULTS`; change them only with tests in `WakePolicy`.
- **Silent stall has no hook event.** `stall`/`subagent-stall`/`context-cliff`/`context-critical`/`compact-hang` are evaluated from `statusline` probes or `check`; hooks update `last_event_at` and therefore postpone stall by definition. `compacting` is derived from `PreCompact`/`PostCompact` timestamps.
- **Context alerts have slow and fast paths.** `context-cliff` needs `context_threshold_pct` held for `context_hold_seconds`; `context-critical` fires immediately at `context_critical_pct` or after `context_pressure_probes` consecutive probes at `context_pressure_pct`, and is suppressed during a compaction and until a fresh probe after `PostCompact`. Probes record `model_id`, `context_window_size`, `context_pct_at` and append `model_events` on model/window changes; such a change resets the slow-hold timer and probe streak for the new window.
- **Compaction events never change `phase`/`classification`.** `PreCompact`/`PostCompact` only record timestamps and clear the context hold; idle compaction has no following `Stop`, so forcing `working` causes a false stall. `PreCompact` also records `last_precompact_trigger` and `precompact_context_pct`; `compacting` is active while `PreCompact` is open and either the trigger is `auto` or the pre-compaction context was at/above `context_threshold_pct`, ending at `PostCompact`, a new prompt, session end, or `compact_stall_seconds`. `PostCompact` clears `high_context_since`, `context_high_streak` and `context_pct_at`; `compact-hang` remains the timeout alert. `_normalize_session` repairs pre-fix state whose `last_event` is a compact event.
- **Subagent transcript layout:** `<main_transcript_dir>/<session_id>/subagents/agent-<agentId>.jsonl` plus `.meta.json`. `_derive_subagent_transcript` prefers a given path containing `/subagents/agent-`, otherwise derives this layout.
- **Main stall is suppressed while a subagent is active**; the active subagent's transcript mtime feeds both the subagent check and main activity.
- **A pending tool call uses `tool_stall_seconds`**, thinking/waiting uses `stall_seconds` (defaults in `DEFAULTS`, printed by `overseer.py config`); `PostToolUse` clears `pending_tool` and resets `failure_streak` / `stop_failures`; `PostToolUseFailure` clears `pending_tool` and increments `failure_streak`.
- **Quota errors are not anomalies.** `StopFailure` text matching `rate_limit`, `429`, `usage limit`, `resets at` etc. sets `waiting-quota` and emits no alert.
- **Notify dedupe** uses `notify_memory` across alert resolution so flapping does not re-notify inside `notify_cooldown_seconds`.
- **Notification text and transport policy live in `notify.py`.** `desktop_message`, `terminal_sequence`, `desktop_backend`, `terminal_backend` and `channel_uses_desktop` are the single place for desktop/terminal notification payloads and backend choice. Probe alerts use the desktop notifier and have no terminal channel. Hook alerts also return a `terminalSequence`: in iTerm2 (`LC_TERMINAL=iTerm2` or `TERM_PROGRAM=iTerm.app`) they send OSC 9 and skip the desktop backend; other terminals send OSC 777 alongside the desktop notification. `evaluate(..., channel="hook")` from `hooks.py` vs the default probe channel drives that choice; adding a terminal backend must not require editing `evaluate` or `hooks.py` call wiring beyond the channel value.
- **Settings edits are spliced, not re-dumped.** `_splice_statusline`/`_remove_statusline` replace only the top-level `statusLine` value, validate that no other key changed, abort if `settings.json` changed while installing, and keep a `settings.json.bak.<stamp>` backup.
- **Input and output hygiene.** Transcript paths are accepted only as `.jsonl` under `<config>/projects`; `agent_id` must match `AGENT_ID_RE`. Stored evidence and `status`/`check`/statusline output strip C0/C1 control characters. State directories are 0700; lock and notify-log files open 0600 with `O_NOFOLLOW`. Statusline runtime directory and `overseer_lib/` are 0700; runtime files are copied to a temp file and replaced atomically, symlinked runtime directories are refused, and `settings.json` backups use `O_EXCL|O_NOFOLLOW`; `_write_settings` serializes installer calls with `state_lock`.
- **Status line wrapper preserves the delegate command** in `delegate_path()` (`<config>/session-overseer/statusline.json`) and runs it with the original raw stdin and `CLAUDE_STATUSLINE_EXTRA_ROWS=1` when the watchdog row is shown; the watchdog row is merged into that reserved blank-left row when present, otherwise appended. Alert rows show only the top label (`+N` for extra alerts); `_merge_extra_row` truncates by display cells (ANSI- and wide-character-aware) to the reserved left width minus one separating cell so delegate columns stay aligned. Delegate failure never suppresses the watchdog row. `refreshInterval` is preserved; `--refresh` overrides it, else the config value `statusline_refresh_seconds`. The cross-plugin extra-row contract is specified in `DEPLOYMENT.md` and exercised against the real `prompt-history-bar` statusline by root `scripts/test_statusline_protocol.py`; keep both sides in step with it.
- **Repo deploy coupling:** `scripts/plugin_deploy_lib.py::statusline_args` unwraps the overseer wrapper by reading `<config>/session-overseer/statusline.json` (`OVERSEER_DELEGATE_REL`) so prompt-history-bar's channel stays green; `plugin-deploy.py update` passes `--force` to prompt-history-bar's installer when wrapped and re-wraps afterwards. Keep `OVERSEER_RUNTIME_REL` in step with `RUNTIME_REL`; `scripts/test_plugin_deploy_overseer.py` asserts both via `ast`, and deploy drift checks compare the entry plus every `overseer_lib/*.py` file.
- **Session state is versioned** (`STATE_VERSION`): `load_session`/`_normalize_session` fill missing fields for older files, discard unknown future versions, keep an empty `classification` while working, and reject unknown `phase`/`classification`; `save_session` is the only writer. Hook phase and classification changes go through `hooks._set_state`; `StateTransitions` tests the event × starting-state contract, including compact events preserving state.
- **Contract tests** in `tests/test_contract_state.py` (`ContractAlignment`, `HostPayloadFixtures`, `StateTransitions`): `hooks.json` events == `_apply_event` branches, README names every `DEFAULTS` key, `_is_our_command` follows `RUNTIME_REL`, `tests/data/` holds documented host payload shapes (docs checked 2026-12-29, not live captures), and every hook event leaves a valid phase/classification and the expected transition.

## Things that will trip you up

- **Unverified live behavior:** whether `statusLine` keeps refreshing while an API request hangs could not be tested here (the sandbox refused pty allocation: `script: openpty: Operation not permitted`). Do not claim it is verified; `watchdog-stale` and `check` exist as fallback.
- **`OVERSEER_NOW` is a test hook** used to drive time without sleeping; it is read by `now_ts()` only, and `OVERSEER_NOW` / `OVERSEER_NOTIFY_LOG` require `OVERSEER_TESTING=1`.
- **Subagent hooks:** `SubagentStart` payload `transcript_path` may be the main transcript, so path detection checks for `/subagents/agent-`.
- **`statusline` accepts `statusline.json` even without installer**; `watchdog-stale` is armed only when that file exists.
- **Tests use `OVERSEER_NOTIFY_DISABLE=1`** for desktop suppression; `OVERSEER_NOTIFY_LOG` records notifications for assertions only when `OVERSEER_TESTING=1` is set.
- **Existing user statusLine is owned by prompt-history-bar on this machine**; installing the wrapper rewrites `settings.json`, so the sandbox-specific rule applies: the user or an exempted update command must run `install-statusline`.
