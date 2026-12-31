#!/usr/bin/env python3
"""Session overseer (监军): detect stuck, looping or abnormal Claude Code sessions.

Entry point for a stdlib-only package; implementation lives in overseer_lib/.
  hook                 read one hook event JSON on stdin and record it
  statusline           statusLine command: probe, delegate, append one line
  check                evaluate every known session once (external timer)
  install-statusline   wrap the configured statusLine command with this one
  status|unattended|config  operator commands used by the plugin skill

State lives under ${OVERSEER_STATE_DIR:-${CLAUDE_CONFIG_DIR:-~/.claude}/session-overseer}.
Nothing here blocks a tool call; only an unattended session on a Stop event may
answer with a block decision, and only when wake is enabled and within limits.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

_SCRIPT_DIR = str(Path(__file__).resolve().parent)
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from overseer_lib.commands import (  # noqa: E402
    _display_width, _merge_extra_row, cmd_check, cmd_config, cmd_status,
    cmd_unattended, handle_statusline, render_line,
)
from overseer_lib.constants import DEFAULTS, PLUGIN_NAME, RUNTIME_REL  # noqa: E402
from overseer_lib.hooks import handle_hook  # noqa: E402
from overseer_lib.installer import (  # noqa: E402
    _is_our_command, _write_settings, cmd_install_statusline,
)
from overseer_lib.notify import terminal_sequence  # noqa: E402
from overseer_lib.store import now_ts, sanitize_text  # noqa: E402

__all__ = [
    "DEFAULTS", "PLUGIN_NAME", "RUNTIME_REL", "_display_width", "_is_our_command",
    "_merge_extra_row", "_write_settings", "cmd_check", "cmd_config",
    "cmd_install_statusline", "cmd_status", "cmd_unattended", "handle_hook",
    "handle_statusline", "main", "now_ts", "render_line", "sanitize_text",
    "terminal_sequence",
]


def main(argv) -> int:
    parser = argparse.ArgumentParser(prog="overseer.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("hook", help="handle one hook event from stdin")
    sub.add_parser("statusline", help="statusLine wrapper: probe, delegate, append a line")
    sub.add_parser("check", help="evaluate every tracked session once")
    p_status = sub.add_parser("status", help="list tracked sessions and alerts")
    p_status.add_argument("--json", action="store_true")
    p_unatt = sub.add_parser("unattended", help="mark a session unattended (wake allowed)")
    p_unatt.add_argument("session_id")
    p_unatt.add_argument("mode", choices=("on", "off"))
    p_cfg = sub.add_parser("config", help="show or set configuration")
    p_cfg.add_argument("--set", action="append", metavar="KEY=VALUE")
    p_inst = sub.add_parser("install-statusline", help="wrap the statusLine command")
    p_inst.add_argument("--set", action="append", metavar="KEY=VALUE",
                        help="delegate=CMD|none or show_line=true|false")
    p_inst.add_argument("--refresh", type=int, default=None)
    p_inst.add_argument("--dry-run", action="store_true")
    p_inst.add_argument("--uninstall", action="store_true")
    args = parser.parse_args(argv)

    if args.command == "hook":
        try:
            raw = sys.stdin.read()
            payload = json.loads(raw) if raw.strip() else {}
        except (ValueError, OSError):
            return 0
        try:
            result = handle_hook(payload if isinstance(payload, dict) else {})
        except Exception as exc:
            if os.environ.get("OVERSEER_DEBUG"):
                print("overseer hook error: %s" % exc, file=sys.stderr)
            return 0
        if result:
            print(json.dumps(result, ensure_ascii=False))
        return 0
    if args.command == "statusline":
        try:
            return handle_statusline()
        except Exception as exc:
            if os.environ.get("OVERSEER_DEBUG"):
                raise
            print("[%s] probe error: %s" % (PLUGIN_NAME, exc))
            return 0
    if args.command == "check":
        return cmd_check(args)
    if args.command == "status":
        return cmd_status(args)
    if args.command == "unattended":
        return cmd_unattended(args)
    if args.command == "config":
        return cmd_config(args)
    if args.command == "install-statusline":
        return cmd_install_statusline(args)
    return 2

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
