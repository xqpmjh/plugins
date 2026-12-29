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

class OverseerDeployTest(DeployTestBase):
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

    def test_overseer_package_runtime_drift_is_reinstalled(self):
        result = self.wrap_with_overseer()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        runtime = (self.config / "statusline" / "session-overseer" / "overseer_lib" / "store.py")
        runtime.write_text("stale\n", encoding="utf-8")
        status, report = self.status_json()
        self.assertEqual(status.returncode, 1)
        ov = next(p for p in report["plugins"] if p["name"] == "session-overseer")
        self.assertTrue(any(c["state"] == "drift" and c["action"] == "overseer-statusline-reinstall"
                            and "store.py" in c["detail"] for c in ov["channels"]))
        update = self.run_script("update", "session-overseer")
        self.assertEqual(update.returncode, 0, update.stdout + update.stderr)
        self.assertEqual(
            runtime.read_bytes(),
            (self.repo / "plugins" / "session-overseer" / "scripts" / "overseer_lib" /
             "store.py").read_bytes(),
        )
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)

    def test_missing_overseer_wrapper_with_recorded_delegate_is_drift(self):
        result = self.wrap_with_overseer()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        settings = json.loads(self.settings_path.read_text())
        settings["statusLine"] = {
            "type": "command",
            "command": "CLAUDE_HISTORY_SCOPE=session CLAUDE_HISTORY_PASTE=1 CLAUDE_HISTORY_LANG=zh "
                       "%s %s" % (shutil.which("python3") or "python3",
                                  self.runtime / "statusline.py"),
            "refreshInterval": 10,
        }
        self.write_json(self.settings_path, settings)
        status, report = self.status_json()
        self.assertEqual(status.returncode, 1)
        ov = next(p for p in report["plugins"] if p["name"] == "session-overseer")
        self.assertTrue(any(c["state"] == "drift" and c["action"] == "overseer-statusline-reinstall"
                            for c in ov["channels"]))
        update = self.run_script("update", "session-overseer")
        self.assertEqual(update.returncode, 0, update.stdout + update.stderr)
        status, report = self.status_json()
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)

    def test_overseer_contract_constants_match_plugin(self):
        deploy_lib = load_module(REAL_REPO / "scripts" / "plugin_deploy_lib.py",
                                 "real_deploy_overseer_contract")
        scripts_dir = REAL_REPO / "plugins" / "session-overseer" / "scripts"
        runtime_rel = None
        for path in sorted(scripts_dir.rglob("*.py")):
            tree = ast.parse(path.read_text())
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
