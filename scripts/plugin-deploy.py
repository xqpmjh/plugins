#!/usr/bin/env python3
"""Inspect and sync local deployments of this repository's plugins.

Usage:
  python3 scripts/plugin-deploy.py status [--json]
  python3 scripts/plugin-deploy.py update [--dry-run] [plugin ...]

Status is read-only and exits 1 when a deployed channel drifts from the repo.
Update only touches channels that are already installed; it never installs a
plugin, changes deployment channels, or edits settings on its own. The
prompt-history-bar statusline refresh uses that plugin's installer, which owns
its settings.json write and backup; session-overseer's wrapper install and
reinstall use its install-statusline command, which writes settings.json with
a backup.
Update inherits the caller's proxy environment (for example under the shell's
myproxy wrapper); it carries no proxy URL or scheme of its own.
"""
from __future__ import annotations

import argparse
import json
import os
import shlex
import subprocess
import sys
from pathlib import Path

from plugin_deploy_lib import (
    AGENT_RUN_EXEMPTION,
    AGENT_RUN_PERMISSION,
    MARKETPLACE,
    PLUGIN_CHANNELS,
    PROMPT_CONTRACT_KEYS,
    ROOT,
    STABLE_REPO,
    channel,
    claude_dir,
    enabled_map,
    git_output,
    inspect,
    inspect_plugin,
    install_runtime_names,
    installed_entries,
    marketplace_clone_path,
    marketplace_versions,
    prompt_installer_contract,
    prompt_runtime,
    read_json,
    repo_version,
    runtime_diff,
    settings_for,
    skill_link_status,
    statusline_args,
    tilde,
)


def print_status(report: dict):
    print("repo: %s @ %s" % (tilde(Path(report["repo"])), report["repo_head"] or "?"))
    clone = report["marketplace_clone"]
    print("marketplace clone: %s @ %s%s" % (
        tilde(Path(clone["path"])), clone["head"] or "?",
        " (dirty)" if clone["clean"] is False else ("" if clone["clean"] else " (not a git checkout)"),
    ))
    for plugin in report["plugins"]:
        print("\n%s (repo %s)" % (plugin["name"], plugin["repo_version"] or "?"))
        for c in plugin["channels"]:
            label = c["state"].upper()
            print("  %-14s %s" % (label, c["detail"]))
            if c["action"]:
                print("  %-14s action: %s" % ("", c["action"]))
    if report["config_errors"]:
        print("\nconfiguration errors:")
        for err in report["config_errors"]:
            print("  " + err)
    if report["actions"]:
        print("\nnext:")
        for action in report["actions"]:
            print("  " + action)
    elif report["clean"]:
        print("\nclean: no deployment drift")


def run_command(cmd, dry_run: bool, env=None):
    print(("would run: " if dry_run else "run: ") + " ".join(shlex.quote(c) for c in cmd))
    if dry_run:
        return True
    try:
        result = subprocess.run(cmd, env=env)
    except OSError as exc:
        print("failed to start %s: %s" % (cmd[0], exc), file=sys.stderr)
        return False
    if result.returncode != 0:
        print("failed (%s): %s" % (result.returncode, " ".join(shlex.quote(c) for c in cmd)), file=sys.stderr)
        return False
    return True


def refresh_marketplace(report: dict, dry_run: bool):
    clone = Path(report["marketplace_clone"]["path"])
    if not (clone / ".git").exists():
        print("marketplace clone missing: %s" % tilde(clone), file=sys.stderr)
        return False
    if report["marketplace_clone"]["clean"] is not True:
        print("marketplace clone is not a clean git checkout; refusing to pull: %s" % tilde(clone), file=sys.stderr)
        return False
    return run_command(["git", "-C", str(clone), "pull", "--ff-only"], dry_run)


def update_plugin(report: dict, names, dry_run: bool):
    selected = names or list(PLUGIN_CHANNELS)
    unknown = [n for n in selected if n not in PLUGIN_CHANNELS]
    if unknown:
        print("unknown plugin(s): %s" % ", ".join(unknown), file=sys.stderr)
        return 2
    by_name = {p["name"]: p for p in report["plugins"]}
    cdir = Path(report["claude_dir"])
    settings = settings_for(cdir)
    changed = False
    ok = True

    marketplace_needed = False
    for name in selected:
        plugin = by_name[name]
        if name == "agent-delegate":
            for c in plugin["channels"]:
                if c["state"] == "drift" and c["action"] == "manual":
                    print("manual configuration required for agent-delegate: %s" % c["detail"], file=sys.stderr)
                    ok = False
        if name == "prompt-history-bar":
            for c in plugin["channels"]:
                if c["state"] == "error" and c["action"] == "manual":
                    print("prompt-history-bar deployment error: %s" % c["detail"], file=sys.stderr)
                    ok = False
        if name == "sensitive-info-guard":
            for c in plugin["channels"]:
                if c["state"] in ("error", "drift") and c["action"] == "manual":
                    print("not changing sensitive-info-guard deployment: %s" % c["detail"], file=sys.stderr)
                    ok = False
        for c in plugin["channels"]:
            if c["action"] == "plugin-update":
                cached = report["marketplace_clone"]["versions"].get(name)
                if cached != plugin["repo_version"]:
                    marketplace_needed = True
    if marketplace_needed:
        if not refresh_marketplace(report, dry_run):
            return 1
        changed = True

    for name in selected:
        plugin = by_name[name]
        for c in plugin["channels"]:
            if c["action"] == "plugin-update":
                for entry in installed_entries(cdir).get(name, []):
                    plugin_id = "%s@%s" % (name, MARKETPLACE)
                    if not enabled_map(settings).get(plugin_id, True):
                        continue
                    cmd = ["claude", "plugin", "update", plugin_id, "--scope", entry["scope"], "-y", "--json"]
                    if not run_command(cmd, dry_run):
                        ok = False
            elif c["action"] == "statusline-reinstall":
                sl = statusline_args(settings, cdir)
                if not sl or not sl.get("active"):
                    detail = (sl or {}).get("error") or (sl or {}).get("detail") or "statusLine is not active"
                    print("cannot refresh statusline runtime: %s" % detail, file=sys.stderr)
                    ok = False
                    continue
                installer = ROOT / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts" / "install.py"
                cmd = [sys.executable, str(installer)] + sl.get("args", [])
                wrapped = bool(sl.get("wrapped"))
                if wrapped:
                    cmd.append("--force")
                runner_env = os.environ.copy()
                runner_env["CLAUDE_CONFIG_DIR"] = str(cdir)
                changed = True
                if not run_command(cmd, dry_run, runner_env):
                    ok = False
                    continue
                if wrapped:
                    overseer = ROOT / "plugins" / "session-overseer" / "scripts" / "overseer.py"
                    if not run_command([sys.executable, str(overseer), "install-statusline"],
                                       dry_run, runner_env):
                        ok = False
            elif c["action"] == "overseer-statusline-reinstall":
                overseer = ROOT / "plugins" / "session-overseer" / "scripts" / "overseer.py"
                runner_env = os.environ.copy()
                runner_env["CLAUDE_CONFIG_DIR"] = str(cdir)
                changed = True
                if not run_command([sys.executable, str(overseer), "install-statusline"],
                                   dry_run, runner_env):
                    ok = False
    if changed and not dry_run:
        report = inspect(cdir)
        print("\n--- after update ---")
        print_status(report)
        if not report["clean"]:
            ok = False
    elif changed and dry_run:
        print("\n(dry run: no files or plugins changed)")
    return 0 if ok else 1


def main(argv):
    parser = argparse.ArgumentParser(prog="plugin-deploy.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p_status = sub.add_parser("status", help="read-only deployment status")
    p_status.add_argument("--json", action="store_true")
    p_update = sub.add_parser("update", help="update already-installed deployments")
    p_update.add_argument("--dry-run", action="store_true")
    p_update.add_argument("plugins", nargs="*")
    args = parser.parse_args(argv)
    cdir = claude_dir()
    report = inspect(cdir)
    if args.command == "status":
        if args.json:
            print(json.dumps(report, ensure_ascii=False, indent=2))
        else:
            print_status(report)
        return 0 if report["clean"] else 1
    return update_plugin(report, args.plugins, args.dry_run)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
