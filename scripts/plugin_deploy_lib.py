from __future__ import annotations

import ast
import json
import os
import shlex
import subprocess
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
    "session-overseer": ("marketplace", "statusline-wrapper"),
}

OVERSEER_RUNTIME_REL = "statusline/session-overseer/overseer.py"
OVERSEER_DELEGATE_REL = "session-overseer/statusline.json"


def overseer_runtime_sources(plugin_dir: Path):
    """Relative runtime path -> source path for the wrapper entry and package."""
    scripts = plugin_dir / "scripts"
    sources = [(Path("overseer.py"), scripts / "overseer.py")]
    pkg = scripts / "overseer_lib"
    if pkg.is_dir():
        for path in sorted(pkg.glob("*.py")):
            sources.append((Path("overseer_lib") / path.name, path))
    return sources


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


def statusline_args(settings: dict, cdir=None):
    sl = settings.get("statusLine")
    if not isinstance(sl, dict) or sl.get("type") != "command":
        return None
    command = sl.get("command")
    if not isinstance(command, str):
        return None
    wrapped = OVERSEER_RUNTIME_REL in command.replace("\\", "/")
    if wrapped:
        stored = read_json((cdir or claude_dir()) / OVERSEER_DELEGATE_REL) or {}
        delegate = stored.get("delegate") if isinstance(stored, dict) else None
        if not isinstance(delegate, str) or not delegate:
            return {"active": False, "wrapped": True,
                    "detail": "statusLine is wrapped by session-overseer with no delegate"}
        command = delegate
    contract = prompt_installer_contract()
    runtime_rel = prompt_runtime(contract)
    if runtime_rel is None:
        return {"active": False, "error": "Prompt History Bar installer contract is unreadable"}
    runtime = (cdir or claude_dir()) / runtime_rel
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
    return {"active": True, "args": args, "env": env, "command": command, "wrapped": wrapped}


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
        sl = statusline_args(settings, cdir)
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
    elif name == "session-overseer":
        if not active_entries:
            channels.append(channel("not-installed", "marketplace plugin not installed"))
        sl = settings.get("statusLine")
        cmd = sl.get("command") if isinstance(sl, dict) and isinstance(sl.get("command"), str) else ""
        wrapped = OVERSEER_RUNTIME_REL in cmd.replace("\\", "/")
        runtime = cdir / OVERSEER_RUNTIME_REL
        runtime_dir = runtime.parent
        if not wrapped:
            stored = read_json(cdir / OVERSEER_DELEGATE_REL) or {}
            recorded = stored.get("delegate") if isinstance(stored, dict) else None
            if isinstance(recorded, str) and recorded:
                channels.append(channel(
                    "drift", "statusline wrapper missing while delegate is recorded",
                    "overseer-statusline-reinstall"))
            else:
                channels.append(channel("not-installed", "statusline wrapper not installed"))
        elif not runtime.is_file():
            channels.append(channel(
                "drift", "statusline wrapper runtime missing: %s" % tilde(runtime),
                "overseer-statusline-reinstall"))
        else:
            sources = overseer_runtime_sources(ROOT / "plugins" / name)
            differing = []
            for rel, source in sources:
                dest = runtime_dir / rel
                if (not source.is_file() or not dest.is_file()
                        or source.read_bytes() != dest.read_bytes()):
                    differing.append(str(rel))
            if differing:
                channels.append(channel(
                    "drift", "statusline wrapper runtime differs from repo: %s (%s)" % (
                        tilde(runtime), ", ".join(differing)),
                    "overseer-statusline-reinstall"))
            else:
                channels.append(channel("ok", "statusline wrapper runtime matches repo (%s)" % tilde(runtime)))
                stored = read_json(cdir / OVERSEER_DELEGATE_REL) or {}
                delegate = stored.get("delegate") if isinstance(stored, dict) else None
                channels.append(channel(
                    "info", "statusline wrapper delegate: %s" % ("present" if delegate else "none")))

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
