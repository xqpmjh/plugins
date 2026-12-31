#!/usr/bin/env python3
# State helper CLI for scripts/agent-run: running-delegation status, credit reports, and `-a auto` selection.
# Standard library only; invoked as `python3 -I scripts/agent-state.py <command> ...`.
import argparse
import os
import sys

# Add the script directory so sibling modules import under `python3 -I`.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import agent_state_credits as credits
import agent_state_running as running


def main(argv):
    parser = argparse.ArgumentParser(prog="agent-state")
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status")
    p_status.add_argument("--running-dir", required=True)
    p_status.add_argument("--json", action="store_true")
    p_status.set_defaults(func=running.cmd_status)

    p_watch = sub.add_parser("watch")
    p_watch.add_argument("--running-dir", required=True)
    p_watch.add_argument("--interval", type=float, default=5.0)
    p_watch.add_argument("--json", action="store_true")
    p_watch.set_defaults(func=running.cmd_watch)

    p_credits = sub.add_parser("credits")
    p_credits.add_argument("--state-dir", required=True)
    p_credits.add_argument("--balances-dir", default="")
    p_credits.add_argument("--json", action="store_true")
    p_credits.add_argument("agents", nargs="+")
    p_credits.set_defaults(func=credits.cmd_credits)

    p_auto = sub.add_parser("auto")
    p_auto.add_argument("--state-dir", required=True)
    p_auto.add_argument("--balances-dir", default="")
    p_auto.add_argument("agents", nargs="+")
    p_auto.set_defaults(func=credits.cmd_auto)

    p_rstart = sub.add_parser("running-start")
    p_rstart.add_argument("--file", required=True)
    p_rstart.add_argument("--pid", type=int, required=True)
    p_rstart.add_argument("--agent", required=True)
    p_rstart.add_argument("--label", default="")
    p_rstart.add_argument("--cwd", default="")
    p_rstart.add_argument("--session-key", default="")
    p_rstart.add_argument("--model", default="")
    p_rstart.add_argument("--effort", default="")
    p_rstart.add_argument("--permission", default="")
    p_rstart.add_argument("--state-dir", default="")
    p_rstart.add_argument("--caller-session", default="")
    p_rstart.add_argument("--interval", type=float, default=5.0)
    p_rstart.add_argument("--started-epoch", type=float, default=None)
    p_rstart.set_defaults(func=running.cmd_running_start)

    p_rbeat = sub.add_parser("running-beat")
    p_rbeat.add_argument("--file", required=True)
    p_rbeat.add_argument("--interval", type=float, default=5.0)
    p_rbeat.add_argument("--parent-pid", type=int, default=0)
    p_rbeat.set_defaults(func=running.cmd_running_beat)

    p_rmodel = sub.add_parser("running-model")
    p_rmodel.add_argument("--file", required=True)
    p_rmodel.add_argument("--model", default="")
    p_rmodel.set_defaults(func=running.cmd_running_model)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
