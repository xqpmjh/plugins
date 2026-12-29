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

from deploy_test_base import (AGENT_RUN_EXEMPTION, AGENT_RUN_PERMISSION,
                              REAL_REPO, SCRIPT, DeployTestBase, load_module)

class DeployCoreTest(DeployTestBase):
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


if __name__ == "__main__":
    unittest.main()
