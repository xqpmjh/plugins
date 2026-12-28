#!/usr/bin/env python3
"""Inspect and sync local deployments of this repository's plugins.

Usage:
  python3 scripts/plugin-deploy.py status [--json]
  python3 scripts/plugin-deploy.py update [--dry-run] [--proxy URL] [plugin ...]

Status is read-only and exits 1 when a deployed channel drifts from the repo.
Update only touches channels that are already installed; it never installs a
plugin, changes deployment channels, or edits settings on its own. The
prompt-history-bar statusline refresh uses that plugin's installer, which owns
its settings.json write and backup.
"""
from __future__ import annotations

import argparse
import ast
import json
import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MARKETPLACE = "xqpmjh-plugins"
STABLE_REPO = "~/Codes/xqpmjh/plugins"
AGENT_RUN_PERMISSION = "Bash(zsh %s/plugins/agent-delegate/scripts/agent-run *)" % STABLE_REPO
AGENT_RUN_EXEMPTION = "zsh %s/plugins/agent-delegate/scripts/agent-run *" % STABLE_REPO

# Channel definitions are part of this repository; DEPLOYMENT.md describes the same matrix.
PLUGIN_CHANNELS = {
    "prompt-history-bar": ("marketplace", "statusline-runtime", "skill-hub"),
    "agent-output-formatter": ("marketplace-or-skills-dir",),
    "sensitive-info-guard": ("skills-dir-symlink",),
    "agent-delegate": ("marketplace", "stable-runner"),
}


def claude_dir() -> Path:
    return Path(os.environ.get("CLAUDE_CONFIG_DIR", "~/.claude")).expanduser()


def read_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def tilde(path: Path) -> str:
    try:
        home = Path.home()
        return "~/" + str(path.resolve().relative_to(home))
    except (OSError, ValueError):
        return str(path)


def repo_version(name: str):
    manifest = read_json(ROOT / "plugins" / name / ".claude-plugin" / "plugin.json")
    return manifest.get("version") if isinstance(manifest, dict) else None


def marketplace_versions():
    data = read_json(ROOT / ".claude-plugin" / "marketplace.json") or {}
    entries = data.get("plugins", [])
    return {e.get("name"): e.get("version") for e in entries if isinstance(e, dict)}


def marketplace_clone_path(cdir: Path) -> Path:
    known = read_json(cdir / "plugins" / "known_marketplaces.json") or {}
    entry = known.get(MARKETPLACE) if isinstance(known, dict) else None
    if isinstance(entry, dict) and entry.get("installLocation"):
        return Path(entry["installLocation"])
    return cdir / "plugins" / "marketplaces" / MARKETPLACE


PROMPT_CONTRACT_KEYS = ("RUNTIME_REL", "COPY_RUNTIME", "STATUSLINE_FLAGS")


def prompt_installer_contract():
    source = ROOT / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts" / "install.py"
    try:
        tree = ast.parse(source.read_text(encoding="utf-8"))
    except (OSError, SyntaxError):
        return None
    contract = {}
    for node in tree.body:
        if not isinstance(node, ast.Assign):
            continue
        for target in node.targets:
            if isinstance(target, ast.Name) and target.id in PROMPT_CONTRACT_KEYS:
                try:
                    contract[target.id] = ast.literal_eval(node.value)
                except (ValueError, TypeError):
                    return None
    if set(contract) != set(PROMPT_CONTRACT_KEYS):
        return None
    if not isinstance(contract["RUNTIME_REL"], str) or not contract["RUNTIME_REL"]:
        return None
    if not isinstance(contract["COPY_RUNTIME"], (list, tuple)):
        return None
    if not isinstance(contract["STATUSLINE_FLAGS"], (list, tuple)):
        return None
    return contract


def prompt_runtime(contract=None):
    contract = prompt_installer_contract() if contract is None else contract
    rel = contract.get("RUNTIME_REL") if contract else None
    return Path(rel) if isinstance(rel, str) and rel else None


def install_runtime_names(contract=None):
    contract = prompt_installer_contract() if contract is None else contract
    names = contract.get("COPY_RUNTIME") if contract else None
    return list(names) if isinstance(names, (list, tuple)) else []


def statusline_args(settings: dict):
    sl = settings.get("statusLine")
    if not isinstance(sl, dict) or sl.get("type") != "command":
        return None
    command = sl.get("command")
    if not isinstance(command, str):
        return None
    contract = prompt_installer_contract()
    runtime_rel = prompt_runtime(contract)
    if runtime_rel is None:
        return {"active": False, "error": "Prompt History Bar installer contract is unreadable"}
    runtime = claude_dir() / runtime_rel
    if str(runtime) not in command:
        return {"active": False, "detail": "statusLine command does not point at %s" % tilde(runtime)}
    try:
        tokens = shlex.split(command)
    except ValueError:
        return {"active": False, "detail": "statusLine command is not parseable"}
    env = {}
    for token in tokens:
        if "=" in token and not token.startswith("-"):
            key, value = token.split("=", 1)
            if key.isidentifier():
                env[key] = value
                continue
        break
    args = []
    for env_name, flag, expected in contract["STATUSLINE_FLAGS"]:
        value = env.get(env_name)
        if expected is None:
            if value:
                args += [flag, value]
        elif value == expected:
            args.append(flag)
    refresh = sl.get("refreshInterval")
    if isinstance(refresh, int) and refresh >= 1:
        args += ["--refresh", str(refresh)]
    return {"active": True, "args": args, "env": env, "command": command}


def runtime_diff():
    contract = prompt_installer_contract()
    runtime_rel = prompt_runtime(contract)
    if runtime_rel is None:
        return ["installer contract unreadable"], [], claude_dir()
    runtime = claude_dir() / runtime_rel
    scripts = ROOT / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts"
    names = install_runtime_names(contract)
    if names:
        names = list(names) + ["install.py"]
    else:
        names = sorted(p.name for p in scripts.glob("*.py") if p.name != "__pycache__")
    changed, missing = [], []
    for name in names:
        src = scripts / name
        dst = runtime / name
        if not dst.is_file():
            missing.append(name)
        elif not src.is_file() or src.read_bytes() != dst.read_bytes():
            changed.append(name)
    return changed, missing, runtime


def installed_entries(cdir: Path):
    data = read_json(cdir / "plugins" / "installed_plugins.json") or {}
    plugins = data.get("plugins", {}) if isinstance(data, dict) else {}
    result = {}
    for key, entries in plugins.items():
        if not isinstance(key, str) or not key.endswith("@" + MARKETPLACE):
            continue
        name = key.split("@", 1)[0]
        rows = []
        if isinstance(entries, list):
            for entry in entries:
                if not isinstance(entry, dict):
                    continue
                rows.append({
                    "scope": entry.get("scope", "user"),
                    "version": entry.get("version"),
                    "path": entry.get("installPath"),
                })
        result[name] = rows
    return result


def settings_for(cdir: Path):
    data = read_json(cdir / "settings.json")
    return data if isinstance(data, dict) else {}


def enabled_map(settings: dict):
    value = settings.get("enabledPlugins", {})
    return value if isinstance(value, dict) else {}


def skill_link_status(cdir: Path, name: str):
    link = cdir / "skills" / name
    exists = link.is_symlink() or link.exists()
    if not exists:
        return {"exists": False, "path": tilde(link), "state": "not-installed"}
    target = link.resolve()
    manifest = read_json(link / ".claude-plugin" / "plugin.json") or {}
    return {
        "exists": True,
        "path": tilde(link),
        "is_symlink": link.is_symlink(),
        "target": str(target),
        "version": manifest.get("version") if isinstance(manifest, dict) else None,
    }


def channel(state: str, detail: str, action: str = ""):
    return {"state": state, "detail": detail, "action": action}


def inspect_plugin(name: str, cdir: Path, settings: dict, installed: dict):
    version = repo_version(name)
    channels = []
    hints = []

    plugin_entries = installed.get(name, [])
    enabled = enabled_map(settings)
    plugin_id = "%s@%s" % (name, MARKETPLACE)
    active_entries = []
    for entry in plugin_entries:
        on = enabled.get(plugin_id, True)
        if on:
            active_entries.append(entry)
        channels.append(channel(
            "info" if not on else ("ok" if entry["version"] == version else "drift"),
            "marketplace plugin %s installed %s (%s)%s" % (
                plugin_id, entry["version"] or "?", entry["scope"],
                "" if on else ", disabled",
            ),
            "" if (not on or entry["version"] == version) else "plugin-update",
        ))

    link = skill_link_status(cdir, name)
    if name == "prompt-history-bar":
        if not active_entries:
            if not any(c["state"] == "info" for c in channels):
                channels.insert(0, channel("not-installed", "marketplace plugin not installed"))
        sl = statusline_args(settings)
        if sl is None:
            channels.append(channel("not-installed", "statusLine not installed"))
        elif sl.get("error"):
            channels.append(channel("error", sl["error"], "manual"))
        elif not sl.get("active"):
            channels.append(channel("not-installed", sl.get("detail", "statusLine not installed")))
        else:
            changed, missing, runtime = runtime_diff()
            if changed or missing:
                parts = []
                if changed:
                    parts.append("differs: " + ", ".join(changed))
                if missing:
                    parts.append("missing: " + ", ".join(missing))
                channels.append(channel("drift", "statusline runtime %s (%s)" % (
                    tilde(runtime), "; ".join(parts)), "statusline-reinstall"))
            else:
                channels.append(channel("ok", "statusline runtime matches repo (%s)" % tilde(runtime)))
            channels.append(channel("info", "statusLine flags: %s" % " ".join(sl.get("args", []))))
        channels.append(channel("info", "skill-hub package script present: %s" % (
            "yes" if (ROOT / "plugins" / "prompt-history-bar" / "package-skill.sh").is_file() else "no")))
    elif name == "sensitive-info-guard":
        target = ROOT / "plugins" / name
        desired = target.resolve()
        if not link["exists"]:
            channels.append(channel("not-installed", "skills-dir symlink missing (%s)" % link["path"]))
        elif not link.get("is_symlink"):
            channels.append(channel("drift", "%s exists but is not a symlink" % link["path"], "manual"))
        elif Path(link["target"]).resolve() != desired:
            channels.append(channel(
                "drift", "%s points at %s, expected %s" % (link["path"], link["target"], desired), "manual"))
        else:
            channels.append(channel("ok", "skills-dir symlink %s -> repo (%s)" % (
                link["path"], link.get("version") or "?")))
        if active_entries and link["exists"]:
            channels.append(channel(
                "error", "name collision: marketplace plugin is installed beside the skills-dir symlink; "
                "resolve the architecture explicitly", "manual"))
        elif active_entries and not link["exists"]:
            channels.append(channel(
                "info", "installed as marketplace plugin; skills-dir symlink channel is not active"))
    elif name == "agent-delegate":
        if not active_entries:
            if not any(c["state"] == "info" for c in channels):
                channels.insert(0, channel("not-installed", "marketplace plugin not installed"))
        expected_repo = Path(STABLE_REPO).expanduser().resolve()
        if ROOT.resolve() != expected_repo:
            channels.append(channel(
                "drift", "checkout is %s; sandbox exemption expects %s" % (
                    tilde(ROOT), STABLE_REPO), "manual"))
        else:
            runner = ROOT / "plugins" / "agent-delegate" / "scripts" / "agent-run"
            if not runner.is_file():
                channels.append(channel("drift", "stable runner missing: %s" % tilde(runner), "manual"))
            else:
                channels.append(channel("ok", "stable runner %s" % tilde(runner)))
        allow = settings.get("permissions", {}).get("allow", [])
        exempt = settings.get("sandbox", {}).get("excludedCommands", [])
        allow_ok = isinstance(allow, list) and AGENT_RUN_PERMISSION in allow
        exempt_ok = isinstance(exempt, list) and AGENT_RUN_EXEMPTION in exempt
        if allow_ok and exempt_ok:
            channels.append(channel("ok", "agent-run permission and sandbox exemption present"))
        else:
            missing = []
            if not allow_ok:
                missing.append("permissions.allow missing %r" % AGENT_RUN_PERMISSION)
            if not exempt_ok:
                missing.append("sandbox.excludedCommands missing %r" % AGENT_RUN_EXEMPTION)
            channels.append(channel("drift", "; ".join(missing), "manual"))
    elif name == "agent-output-formatter":
        if not active_entries and not link["exists"]:
            channels.append(channel("not-installed", "kept, not installed (as declared)"))
        elif link["exists"]:
            channels.append(channel(
                "info", "skills-dir path %s (%s)" % (link["path"], link.get("version") or "?")))
        if active_entries and link["exists"]:
            channels.append(channel(
                "error", "name collision: marketplace plugin and skills-dir path both exist", "manual"))

    drift = any(c["state"] in ("drift", "error") for c in channels)
    if any(c["state"] == "drift" for c in channels):
        hints.append("python3 scripts/plugin-deploy.py update %s" % name)
    return {
        "name": name,
        "repo_version": version,
        "channels": channels,
        "drift": drift,
        "hints": hints,
    }


def inspect(cdir: Path):
    settings = settings_for(cdir)
    installed = installed_entries(cdir)
    clone = marketplace_clone_path(cdir)
    clone_versions = {}
    if (clone / ".claude-plugin" / "marketplace.json").is_file():
        data = read_json(clone / ".claude-plugin" / "marketplace.json") or {}
        clone_versions = {e.get("name"): e.get("version") for e in data.get("plugins", []) if isinstance(e, dict)}
    plugins = [inspect_plugin(name, cdir, settings, installed) for name in PLUGIN_CHANNELS]
    config_errors = []
    repo_names = set(marketplace_versions())
    configured = set(PLUGIN_CHANNELS)
    if repo_names != configured:
        missing = sorted(repo_names - configured)
        extra = sorted(configured - repo_names)
        if missing:
            config_errors.append("plugin-deploy.py has no channel config for: %s" % ", ".join(missing))
        if extra:
            config_errors.append("plugin-deploy.py config names plugins absent from marketplace: %s" % ", ".join(extra))
    actions = []
    for p in plugins:
        for h in p["hints"]:
            if h not in actions:
                actions.append(h)
    clone_git = (clone / ".git").exists()
    clone_clean = (git_output(clone, ["status", "--porcelain"]) == "") if clone_git else None
    return {
        "repo": str(ROOT),
        "repo_head": git_output(ROOT, ["rev-parse", "--short", "HEAD"]) or "",
        "claude_dir": str(cdir),
        "marketplace_clone": {
            "path": str(clone),
            "head": git_output(clone, ["rev-parse", "--short", "HEAD"]) or "",
            "versions": clone_versions,
            "clean": clone_clean,
        },
        "plugins": plugins,
        "config_errors": config_errors,
        "actions": actions,
        "clean": not config_errors and not any(p["drift"] for p in plugins),
    }


def git_output(cwd: Path, args):
    try:
        result = subprocess.run(["git", "-C", str(cwd)] + args, capture_output=True, text=True)
    except OSError:
        return None
    return result.stdout.strip() if result.returncode == 0 else None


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


def proxy_env(proxy):
    env = os.environ.copy()
    if proxy:
        for key in ("http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
            env[key] = proxy
    return env


def refresh_marketplace(report: dict, dry_run: bool, env):
    clone = Path(report["marketplace_clone"]["path"])
    if not (clone / ".git").exists():
        print("marketplace clone missing: %s" % tilde(clone), file=sys.stderr)
        return False
    if report["marketplace_clone"]["clean"] is not True:
        print("marketplace clone is not a clean git checkout; refusing to pull: %s" % tilde(clone), file=sys.stderr)
        return False
    return run_command(["git", "-C", str(clone), "pull", "--ff-only"], dry_run, env)


def update_plugin(report: dict, names, dry_run: bool, proxy):
    env = proxy_env(proxy)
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
        if not refresh_marketplace(report, dry_run, env):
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
                    if not run_command(cmd, dry_run, env):
                        ok = False
            elif c["action"] == "statusline-reinstall":
                sl = statusline_args(settings)
                if not sl or not sl.get("active"):
                    detail = (sl or {}).get("error") or (sl or {}).get("detail") or "statusLine is not active"
                    print("cannot refresh statusline runtime: %s" % detail, file=sys.stderr)
                    ok = False
                    continue
                installer = ROOT / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts" / "install.py"
                cmd = [sys.executable, str(installer)] + sl.get("args", [])
                runner_env = os.environ.copy()
                runner_env["CLAUDE_CONFIG_DIR"] = str(cdir)
                changed = True
                if not run_command(cmd, dry_run, runner_env):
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
    p_update.add_argument("--proxy", help="proxy URL exported as http(s)_proxy for git/claude")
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
    return update_plugin(report, args.plugins, args.dry_run, args.proxy)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
