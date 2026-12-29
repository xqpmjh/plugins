#!/usr/bin/env python3
"""Tests for scripts/plugin-deploy.py using isolated temporary HOME/config dirs."""
from __future__ import annotations

import ast
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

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


class DeployTest(unittest.TestCase):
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
        (self.repo / "plugins" / "session-overseer" / "scripts").mkdir(parents=True)
        shutil.copyfile(
            REAL_REPO / "plugins" / "session-overseer" / "scripts" / "overseer.py",
            self.repo / "plugins" / "session-overseer" / "scripts" / "overseer.py",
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

    def test_clean_fixture_exits_zero(self):
        result, report = self.status_json()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(report["clean"])
        self.assertEqual(report["config_errors"], [])

    def test_detects_plugin_and_runtime_drift(self):
        installed = json.loads((self.config / "plugins" / "installed_plugins.json").read_text())
        installed["plugins"]["prompt-history-bar@xqpmjh-plugins"][0]["version"] = "0.0.1"
        self.write_json(self.config / "plugins" / "installed_plugins.json", installed)
        (self.runtime / "history_bar.py").write_text("stale\n", encoding="utf-8")
        result, report = self.status_json()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(report["clean"])
        ph = next(p for p in report["plugins"] if p["name"] == "prompt-history-bar")
        states = [(c["state"], c["action"]) for c in ph["channels"]]
        self.assertIn(("drift", "plugin-update"), states)
        self.assertIn(("drift", "statusline-reinstall"), states)
        human = self.run_script("status")
        self.assertIn("DRIFT", human.stdout)
        self.assertIn("update prompt-history-bar", human.stdout)

    def test_update_dry_run_changes_nothing(self):
        installed = json.loads((self.config / "plugins" / "installed_plugins.json").read_text())
        installed["plugins"]["prompt-history-bar@xqpmjh-plugins"][0]["version"] = "0.0.1"
        self.write_json(self.config / "plugins" / "installed_plugins.json", installed)
        (self.runtime / "history_bar.py").write_text("stale\n", encoding="utf-8")
        before = self.snapshot()
        result = self.run_script("update", "--dry-run", "prompt-history-bar")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("claude plugin update prompt-history-bar@xqpmjh-plugins --scope user", result.stdout)
        self.assertIn("install.py --lang zh --paste --session --refresh 10", result.stdout)
        self.assertEqual(before, self.snapshot())

    def test_sensitive_collision_is_reported_and_not_changed(self):
        installed = json.loads((self.config / "plugins" / "installed_plugins.json").read_text())
        installed["plugins"]["sensitive-info-guard@xqpmjh-plugins"] = [{
            "scope": "user", "version": "0.2.12", "installPath": str(self.config / "plugins" / "cache" / "sig"),
        }]
        self.write_json(self.config / "plugins" / "installed_plugins.json", installed)
        result, report = self.status_json()
        self.assertEqual(result.returncode, 1)
        sig = next(p for p in report["plugins"] if p["name"] == "sensitive-info-guard")
        self.assertTrue(any(c["state"] == "error" and "collision" in c["detail"] for c in sig["channels"]))
        link = self.config / "skills" / "sensitive-info-guard"
        target = link.resolve()
        before = self.snapshot()
        update = self.run_script("update", "--dry-run", "sensitive-info-guard")
        self.assertEqual(update.returncode, 1)
        self.assertIn("not changing sensitive-info-guard deployment", update.stderr)
        self.assertEqual(target, link.resolve())
        self.assertEqual(before, self.snapshot())

    def test_missing_agent_run_exemption_is_reported(self):
        settings = json.loads(self.settings_path.read_text())
        settings["sandbox"]["excludedCommands"] = []
        self.write_json(self.settings_path, settings)
        result, report = self.status_json()
        self.assertEqual(result.returncode, 1)
        agent = next(p for p in report["plugins"] if p["name"] == "agent-delegate")
        details = " ".join(c["detail"] for c in agent["channels"])
        self.assertIn("sandbox.excludedCommands missing", details)

    def test_update_runs_fake_cli_and_real_statusline_installer(self):
        installed = json.loads((self.config / "plugins" / "installed_plugins.json").read_text())
        installed["plugins"]["prompt-history-bar@xqpmjh-plugins"][0]["version"] = "0.0.1"
        self.write_json(self.config / "plugins" / "installed_plugins.json", installed)
        (self.runtime / "history_bar.py").write_text("stale\n", encoding="utf-8")
        bindir = self.fake_claude()
        log = self.home / "claude.log"
        env = self.env()
        env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
        env["FAKE_CLAUDE_LOG"] = str(log)
        env["FAKE_VERSION"] = json.loads(
            (self.repo / "plugins" / "prompt-history-bar" / ".claude-plugin" / "plugin.json").read_text()
        )["version"]
        result = subprocess.run(
            [sys.executable, str(self.repo / "scripts" / "plugin-deploy.py"), "update", "prompt-history-bar"],
            env=env, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("plugin update prompt-history-bar@xqpmjh-plugins --scope user -y --json",
                      log.read_text(encoding="utf-8"))
        self.assertEqual(
            (self.runtime / "history_bar.py").read_bytes(),
            (self.repo / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts" /
             "history_bar.py").read_bytes(),
        )
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
        self.assertTrue(report["clean"])

    def test_update_inherits_proxy_environment(self):
        installed = json.loads((self.config / "plugins" / "installed_plugins.json").read_text())
        installed["plugins"]["prompt-history-bar@xqpmjh-plugins"][0]["version"] = "0.0.1"
        self.write_json(self.config / "plugins" / "installed_plugins.json", installed)
        bindir = self.fake_claude()
        log = self.home / "claude.log"
        env = self.env()
        env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
        env["FAKE_CLAUDE_LOG"] = str(log)
        env["FAKE_VERSION"] = json.loads(
            (self.repo / "plugins" / "prompt-history-bar" / ".claude-plugin" / "plugin.json").read_text()
        )["version"]
        env["HTTPS_PROXY"] = "http://proxy.invalid:8080"
        env["ALL_PROXY"] = "socks5h://127.0.0.1:10808"
        env["https_proxy"] = "http://proxy.invalid:8080"
        env["all_proxy"] = "socks5h://127.0.0.1:10808"
        result = subprocess.run(
            [sys.executable, str(self.repo / "scripts" / "plugin-deploy.py"), "update", "prompt-history-bar"],
            env=env, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        lines = log.read_text(encoding="utf-8").splitlines()
        self.assertIn("plugin update prompt-history-bar@xqpmjh-plugins --scope user -y --json", lines[0])
        logged = json.loads(lines[1])
        self.assertEqual(logged["HTTPS_PROXY"], "http://proxy.invalid:8080")
        self.assertEqual(logged["ALL_PROXY"], "socks5h://127.0.0.1:10808")
        self.assertEqual(logged["https_proxy"], "http://proxy.invalid:8080")
        self.assertEqual(logged["all_proxy"], "socks5h://127.0.0.1:10808")

    def test_missing_channel_config_is_reported(self):
        manifest = self.repo / ".claude-plugin" / "marketplace.json"
        data = json.loads(manifest.read_text())
        data["plugins"].append({"name": "new-plugin", "source": "./plugins/new-plugin",
                                "description": "x", "version": "0.0.1"})
        self.write_json(manifest, data)
        result, report = self.status_json()
        self.assertEqual(result.returncode, 1)
        self.assertIn("new-plugin", " ".join(report["config_errors"]))

    def test_statusline_flags_follow_installer_contract(self):
        deploy = load_module(self.repo / "scripts" / "plugin-deploy.py", "copied_deploy")
        installer = load_module(
            self.repo / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar" / "scripts" / "install.py",
            "copied_installer",
        )
        self.assertEqual(deploy.prompt_runtime(), Path("statusline/prompt-history-bar"))
        self.assertEqual(list(deploy.prompt_installer_contract()["COPY_RUNTIME"]), list(installer.COPY_RUNTIME))
        command = installer.build_command(
            "python3", self.runtime / "statusline.py",
            {"lang": "zh", "paste": True, "session": True},
        )
        settings = {"statusLine": {"type": "command", "command": command, "refreshInterval": 10}}
        with mock.patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": str(self.config)}):
            parsed = deploy.statusline_args(settings)
        self.assertEqual(parsed["args"], ["--lang", "zh", "--paste", "--session", "--refresh", "10"])

    def test_unreadable_installer_contract_fails_status_and_update(self):
        installer = (
            self.repo / "plugins" / "prompt-history-bar" / "skills" / "prompt-history-bar"
            / "scripts" / "install.py"
        )
        source = installer.read_text(encoding="utf-8")
        self.assertIn("STATUSLINE_FLAGS = (", source)
        installer.write_text(source.replace(
            "STATUSLINE_FLAGS = (",
            'STATUSLINE_FLAGS = (("CLAUDE_X", "--x", "a" + "b"),',
            1,
        ), encoding="utf-8")
        deploy = load_module(self.repo / "scripts" / "plugin-deploy.py", "broken_contract_deploy")
        self.assertIsNone(deploy.prompt_installer_contract())
        result, report = self.status_json()
        self.assertEqual(result.returncode, 1)
        ph = next(p for p in report["plugins"] if p["name"] == "prompt-history-bar")
        self.assertTrue(any(c["state"] == "error" and "contract" in c["detail"] for c in ph["channels"]))
        before = self.snapshot()
        update = self.run_script("update", "--dry-run", "prompt-history-bar")
        self.assertEqual(update.returncode, 1)
        self.assertIn("contract", update.stderr)
        self.assertEqual(before, self.snapshot())

    def wrap_with_overseer(self):
        return subprocess.run(
            [sys.executable,
             str(self.repo / "plugins" / "session-overseer" / "scripts" / "overseer.py"),
             "install-statusline"],
            env=self.env(), capture_output=True, text=True,
        )

    def test_overseer_statusline_wrapper_keeps_prompt_history_bar_channel_green(self):
        result = self.wrap_with_overseer()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
        self.assertTrue(report["clean"], report)
        ph = next(p for p in report["plugins"] if p["name"] == "prompt-history-bar")
        self.assertTrue(any(c["state"] == "ok" and "statusline runtime matches" in c["detail"]
                            for c in ph["channels"]))
        self.assertTrue(any("--lang zh --paste --session --refresh 10" in c["detail"]
                            for c in ph["channels"]))
        ov = next(p for p in report["plugins"] if p["name"] == "session-overseer")
        self.assertTrue(any(c["state"] == "ok" and "wrapper runtime matches" in c["detail"]
                            for c in ov["channels"]))
        self.assertTrue(any("delegate: present" in c["detail"] for c in ov["channels"]))

    def test_prompt_history_bar_reinstall_keeps_overseer_wrapper(self):
        result = self.wrap_with_overseer()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        (self.runtime / "history_bar.py").write_text("stale\n", encoding="utf-8")
        update = self.run_script("update", "prompt-history-bar")
        self.assertEqual(update.returncode, 0, update.stdout + update.stderr)
        settings = json.loads(self.settings_path.read_text())
        self.assertIn("statusline/session-overseer/overseer.py", settings["statusLine"]["command"])
        self.assertEqual(settings["statusLine"]["refreshInterval"], 10)
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
        self.assertTrue(report["clean"], report)

    def test_overseer_wrapper_runtime_drift_is_reinstalled(self):
        result = self.wrap_with_overseer()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        runtime = self.config / "statusline" / "session-overseer" / "overseer.py"
        runtime.write_text("stale\n", encoding="utf-8")
        status, report = self.status_json()
        self.assertEqual(status.returncode, 1)
        ov = next(p for p in report["plugins"] if p["name"] == "session-overseer")
        self.assertTrue(any(c["state"] == "drift" and c["action"] == "overseer-statusline-reinstall"
                            for c in ov["channels"]))
        update = self.run_script("update", "session-overseer")
        self.assertEqual(update.returncode, 0, update.stdout + update.stderr)
        self.assertEqual(runtime.read_bytes(),
                         (self.repo / "plugins" / "session-overseer" / "scripts" / "overseer.py").read_bytes())
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)

    def test_overseer_contract_constants_match_plugin(self):
        deploy_lib = load_module(REAL_REPO / "scripts" / "plugin_deploy_lib.py",
                                 "real_deploy_overseer_contract")
        tree = ast.parse((REAL_REPO / "plugins" / "session-overseer" / "scripts" / "overseer.py").read_text())
        runtime_rel = None
        for node in tree.body:
            if isinstance(node, ast.Assign) and any(
                    isinstance(t, ast.Name) and t.id == "RUNTIME_REL" for t in node.targets):
                runtime_rel = "/".join(ast.literal_eval(node.value))
        self.assertEqual(runtime_rel + "/overseer.py", deploy_lib.OVERSEER_RUNTIME_REL)
        self.assertEqual(deploy_lib.OVERSEER_DELEGATE_REL, "session-overseer/statusline.json")

    def test_overseer_wrapper_with_state_dir_override_keeps_delegate(self):
        env = self.env()
        env["OVERSEER_STATE_DIR"] = str(self.home / "custom-state")
        result = subprocess.run(
            [sys.executable,
             str(self.repo / "plugins" / "session-overseer" / "scripts" / "overseer.py"),
             "install-statusline"],
            env=env, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.home / "custom-state" / "statusline.json").exists())
        self.assertTrue((self.config / "session-overseer" / "statusline.json").is_file())
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
        self.assertTrue(report["clean"], report)
        ph = next(p for p in report["plugins"] if p["name"] == "prompt-history-bar")
        self.assertTrue(any("--lang zh --paste --session --refresh 10" in c["detail"]
                            for c in ph["channels"]))
        ov = next(p for p in report["plugins"] if p["name"] == "session-overseer")
        self.assertTrue(any("delegate: present" in c["detail"] for c in ov["channels"]))

    def test_overseer_documented_paths_match_runtime_contract(self):
        deploy_lib = load_module(REAL_REPO / "scripts" / "plugin_deploy_lib.py",
                                 "real_deploy_overseer_doc_paths")
        runtime_rel = deploy_lib.OVERSEER_RUNTIME_REL
        delegate_rel = deploy_lib.OVERSEER_DELEGATE_REL
        runtime_docs = [
            "DEPLOYMENT.md",
            "plugins/session-overseer/CLAUDE.md",
            "plugins/session-overseer/skills/session-overseer/SKILL.md",
        ]
        delegate_docs = runtime_docs + ["plugins/session-overseer/README.md"]
        for rel in runtime_docs:
            self.assertIn(runtime_rel, (REAL_REPO / rel).read_text(encoding="utf-8"), rel)
        for rel in delegate_docs:
            self.assertIn(delegate_rel, (REAL_REPO / rel).read_text(encoding="utf-8"), rel)

    def test_documented_agent_run_paths_match_stable_runner(self):
        deploy = load_module(SCRIPT, "real_deploy")
        expected = deploy.STABLE_REPO + "/plugins/agent-delegate/scripts/agent-run"
        files = [REAL_REPO / "DEPLOYMENT.md", REAL_REPO / "CLAUDE.md"]
        files += sorted((REAL_REPO / "plugins" / "agent-delegate").rglob("*.md"))
        pattern = re.compile(r"(?:~/|/)[^\s`\"']*agent-delegate/scripts/agent-run")
        found = []
        for path in files:
            if not path.is_file():
                continue
            for match in pattern.finditer(path.read_text(encoding="utf-8")):
                found.append((str(path.relative_to(REAL_REPO)), match.group(0)))
        self.assertTrue(found)
        self.assertEqual([(path, value) for path, value in found if value != expected], [])


if __name__ == "__main__":
    unittest.main()
