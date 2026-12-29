#!/usr/bin/env python3
"""Shared fixture for the deployment test modules."""
from __future__ import annotations

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REAL_REPO = Path(__file__).resolve().parent.parent
SCRIPT = REAL_REPO / "scripts" / "plugin-deploy.py"
AGENT_RUN_PERMISSION = "Bash(zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *)"
AGENT_RUN_EXEMPTION = "zsh ~/Codes/xqpmjh/plugins/plugins/agent-delegate/scripts/agent-run *"


def load_module(path, name):
    script_dir = str(Path(path).parent)
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.path.insert(0, script_dir)
    sys.modules.pop("plugin_deploy_lib", None)
    try:
        spec.loader.exec_module(module)
    finally:
        sys.path.remove(script_dir)
    return module


class DeployTestBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.repo = self.home / "Codes" / "xqpmjh" / "plugins"
        (self.repo / "scripts").mkdir(parents=True)
        shutil.copyfile(SCRIPT, self.repo / "scripts" / "plugin-deploy.py")
        shutil.copyfile(
            REAL_REPO / "scripts" / "plugin_deploy_lib.py",
            self.repo / "scripts" / "plugin_deploy_lib.py",
        )
        (self.repo / ".claude-plugin").mkdir(parents=True)
        shutil.copyfile(
            REAL_REPO / ".claude-plugin" / "marketplace.json",
            self.repo / ".claude-plugin" / "marketplace.json",
        )
        for name in ("prompt-history-bar", "agent-output-formatter", "sensitive-info-guard",
                     "agent-delegate", "session-overseer"):
            src = REAL_REPO / "plugins" / name / ".claude-plugin" / "plugin.json"
            dst = self.repo / "plugins" / name / ".claude-plugin" / "plugin.json"
            dst.parent.mkdir(parents=True)
            shutil.copyfile(src, dst)
        scripts = self.repo / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts"
        shutil.copytree(
            REAL_REPO / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts",
            scripts,
            ignore=shutil.ignore_patterns("__pycache__"),
        )
        shutil.copyfile(
            REAL_REPO / "plugins" / "prompt-history-bar" / "package-skill.sh",
            self.repo / "plugins" / "prompt-history-bar" / "package-skill.sh",
        )
        (self.repo / "plugins" / "agent-delegate" / "scripts").mkdir(parents=True)
        shutil.copyfile(
            REAL_REPO / "plugins" / "agent-delegate" / "scripts" / "agent-run",
            self.repo / "plugins" / "agent-delegate" / "scripts" / "agent-run",
        )
        shutil.copytree(
            REAL_REPO / "plugins" / "session-overseer" / "scripts",
            self.repo / "plugins" / "session-overseer" / "scripts",
            ignore=shutil.ignore_patterns("__pycache__"),
        )
        self.config = self.home / ".claude"
        self.config.mkdir()
        self.runtime = self.config / "statusline" / "prompt-history-bar"
        shutil.copytree(scripts, self.runtime)
        self.clone = self.config / "plugins" / "marketplaces" / "xqpmjh-plugins"
        (self.clone / ".claude-plugin").mkdir(parents=True)
        shutil.copyfile(
            REAL_REPO / ".claude-plugin" / "marketplace.json",
            self.clone / ".claude-plugin" / "marketplace.json",
        )
        versions = {e["name"]: e["version"] for e in json.loads(
            (REAL_REPO / ".claude-plugin" / "marketplace.json").read_text())["plugins"]}
        self.write_json(self.config / "plugins" / "installed_plugins.json", {
            "version": 2,
            "plugins": {
                "prompt-history-bar@xqpmjh-plugins": [{
                    "scope": "user", "version": versions["prompt-history-bar"],
                    "installPath": str(self.config / "plugins" / "cache" / "ph"),
                }],
                "agent-delegate@xqpmjh-plugins": [{
                    "scope": "user", "version": versions["agent-delegate"],
                    "installPath": str(self.config / "plugins" / "cache" / "ad"),
                }],
            },
        })
        self.write_json(self.settings_path, {
            "enabledPlugins": {
                "prompt-history-bar@xqpmjh-plugins": True,
                "agent-delegate@xqpmjh-plugins": True,
            },
            "statusLine": {
                "type": "command",
                "command": "CLAUDE_HISTORY_SCOPE=session CLAUDE_HISTORY_PASTE=1 CLAUDE_HISTORY_LANG=zh "
                           "%s %s" % (shutil.which("python3") or "python3", self.runtime / "statusline.py"),
                "refreshInterval": 10,
            },
            "permissions": {"allow": [AGENT_RUN_PERMISSION]},
            "sandbox": {"excludedCommands": [AGENT_RUN_EXEMPTION]},
        })
        (self.config / "skills").mkdir()
        (self.config / "skills" / "sensitive-info-guard").symlink_to(
            self.repo / "plugins" / "sensitive-info-guard"
        )

    @property
    def settings_path(self):
        return self.config / "settings.json"

    def write_json(self, path, data):
        path.write_text(json.dumps(data), encoding="utf-8")

    def env(self):
        env = os.environ.copy()
        env["HOME"] = str(self.home)
        env["CLAUDE_CONFIG_DIR"] = str(self.config)
        return env

    def run_script(self, *args):
        return subprocess.run(
            [sys.executable, str(self.repo / "scripts" / "plugin-deploy.py")] + list(args),
            env=self.env(), capture_output=True, text=True,
        )

    def fake_claude(self):
        bindir = self.home / "bin"
        bindir.mkdir()
        tool = bindir / "claude"
        tool.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "with open(os.environ['FAKE_CLAUDE_LOG'], 'a') as fh:\n"
            "    fh.write(' '.join(sys.argv[1:]) + '\\n')\n"
            "    fh.write(json.dumps({k: os.environ.get(k) for k in "
            "('HTTPS_PROXY', 'ALL_PROXY', 'https_proxy', 'all_proxy')}) + '\\n')\n"
            "path = os.path.join(os.environ['CLAUDE_CONFIG_DIR'], 'plugins', 'installed_plugins.json')\n"
            "data = json.load(open(path))\n"
            "for key, entries in data['plugins'].items():\n"
            "    if key.startswith('prompt-history-bar@'):\n"
            "        for entry in entries:\n"
            "            entry['version'] = os.environ['FAKE_VERSION']\n"
            "json.dump(data, open(path, 'w'))\n"
            "print(json.dumps({'ok': True}))\n",
            encoding="utf-8",
        )
        tool.chmod(0o755)
        return bindir

    def status_json(self):
        result = self.run_script("status", "--json")
        return result, json.loads(result.stdout)

    def snapshot(self):
        return {
            str(p.relative_to(self.home)): p.read_bytes() if p.is_file() and not p.is_symlink() else None
            for p in sorted(self.home.rglob("*"))
        }
