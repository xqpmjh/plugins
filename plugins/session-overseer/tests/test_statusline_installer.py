import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from overseer_test_base import BASE, DATA, OverseerCase, ROOT, SCRIPT, load_ov

class StatuslineAndInstaller(OverseerCase):
    def write_settings(self, data):
        path = self.config / "settings.json"
        path.write_text(json.dumps(data, indent=2) + "\n")
        return path

    def test_statusline_format_is_english_and_omits_context_percentage(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        out = self.probe(pct=27)
        self.assertIn("overseer: working", out)
        self.assertNotIn("27%", out)
        res = self.run_cli(["statusline"], {})
        self.assertIn("overseer: probe ok", res.stdout)
        self.set_config(lang="zh")
        self.assertIn("监军: 工作中", self.probe(pct=27))

    def test_wrapper_preserves_delegate_and_appends_line(self):
        delegate = "python3 %s" % (self.tmp / "delegate.py")
        (self.tmp / "delegate.py").write_text("import sys; sys.stdin.read(); print('LEFT ROW')\n")
        settings_path = self.write_settings({
            "model": "x",
            "statusLine": {"type": "command", "command": delegate, "refreshInterval": 10},
        })
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(settings_path.read_text())
        self.assertIn("statusline/session-overseer/overseer.py", data["statusLine"]["command"])
        self.assertEqual(data["statusLine"]["refreshInterval"], 10)
        self.assertEqual(data["model"], "x")
        self.assertTrue(list(self.config.glob("settings.json.bak.*")))
        runtime = self.config / "statusline" / "session-overseer" / "overseer.py"
        self.assertTrue(runtime.is_file())
        stored = json.loads((self.config / "session-overseer" / "statusline.json").read_text())
        self.assertEqual(stored["delegate"], delegate)
        out = self.probe(pct=20)
        self.assertIn("LEFT ROW", out)
        self.assertIn("overseer:", out.splitlines()[-1])
        # The installed command from settings.json itself runs the wrapper end to end.
        installed_cmd = data["statusLine"]["command"]
        res2 = subprocess.run(
            installed_cmd, shell=True,
            input=json.dumps({"session_id": "s1", "context_window": {"used_percentage": 30}}),
            text=True, capture_output=True, env=self.env,
        )
        self.assertEqual(res2.returncode, 0, res2.stderr)
        self.assertIn("LEFT ROW", res2.stdout)
        self.assertIn("overseer:", res2.stdout)
        # Uninstall restores the original command and refreshInterval.
        res = self.run_cli(["install-statusline", "--uninstall"])
        self.assertEqual(res.returncode, 0, res.stderr)
        restored = json.loads(settings_path.read_text())
        self.assertEqual(restored["statusLine"], {"type": "command", "command": delegate,
                                                  "refreshInterval": 10})
        self.assertEqual(restored["model"], "x")

    def test_wrapper_reserves_extra_row_for_delegate(self):
        delegate = "python3 %s" % (self.tmp / "delegate.py")
        (self.tmp / "delegate.py").write_text(
            "import os, sys\n"
            "sys.stdin.read()\n"
            "extra = os.environ.get('CLAUDE_STATUSLINE_EXTRA_ROWS', 'unset')\n"
            "print('ROW EXTRA=%s' % extra)\n"
            "print('OTHER')\n"
            "if extra == '1':\n"
            "    print('    ' + ' ' * 36 + '\\x1b[3;38;5;111mhistory\\x1b[0m')\n"
        )
        self.write_settings({"statusLine": {"type": "command", "command": delegate}})
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        out = self.probe(pct=20)
        lines = out.splitlines()
        self.assertEqual(len(lines), 3, out)
        self.assertIn("ROW EXTRA=1", lines[0])
        self.assertEqual(lines[1].strip(), "OTHER")
        self.assertIn("overseer:", lines[2])
        self.assertIn("history", lines[2])
        res = self.run_cli(["install-statusline", "--set", "show_line=false"])
        self.assertEqual(res.returncode, 0, res.stderr)
        out = self.probe(pct=20)
        self.assertNotIn("overseer:", out)
        lines = out.splitlines()
        self.assertEqual(len(lines), 2, out)
        self.assertIn("ROW EXTRA=0", lines[0])

    def test_alert_row_is_short_and_extra_row_is_width_clamped(self):
        mod = load_ov()
        session = {"phase": "working", "alerts": {
            "stall": {"since": 2, "evidence": "no activity for 18m (last event PostCompact)"},
            "context-cliff": {"since": 1, "evidence": "context 95% for 5m without compaction"}}}
        line = mod.render_line(session, mod.DEFAULTS)
        plain = re.sub(r"\x1b\[[0-9;]*m", "", line)
        self.assertEqual(plain, "overseer: stalled +1")
        unknown = mod.render_line({"phase": "working", "alerts": {"new-kind": {"since": 1}}},
                                  mod.DEFAULTS)
        self.assertEqual(re.sub(r"\x1b\[[0-9;]*m", "", unknown), "overseer: new-kind")
        merged = mod._merge_extra_row(b"ROW\n" + b" " * 20 + b"HISTORY",
                                      "\x1b[31m" + "X" * 60 + "\x1b[0m")
        self.assertIsNotNone(merged)
        last = merged.decode("utf-8").splitlines()[-1]
        self.assertTrue(last.endswith(" HISTORY"))
        self.assertIn("…", last)
        self.assertEqual(mod._display_width(last.split("HISTORY")[0]), 20)
        merged = mod._merge_extra_row(b"ROW\n" + b" " * 10 + b"HISTORY",
                                      "\x1b[31m" + "中" * 20 + "\x1b[0m")
        last = merged.decode("utf-8").splitlines()[-1]
        self.assertTrue(last.endswith(" HISTORY"))
        prefix = last.split("HISTORY")[0]
        self.assertEqual(mod._display_width(prefix), 10)
        self.assertTrue(prefix.endswith("\x1b[0m "))

    def test_extra_row_merge_handles_crlf_and_narrow_reserve(self):
        mod = load_ov()
        merged = mod._merge_extra_row(
            b"ROW\r\n" + b" " * 20 + b"HISTORY\r\n", "overseer: idle")
        self.assertIsNotNone(merged)
        lines = merged.splitlines()
        self.assertEqual(len(lines), 2, merged)
        self.assertTrue(lines[-1].endswith(b" HISTORY"), lines)
        self.assertEqual(mod._display_width(lines[-1].split(b"HISTORY")[0].decode()), 20)
        merged = mod._merge_extra_row(b"ROW\r\n\r\n", "overseer: idle")
        self.assertIsNotNone(merged)
        lines = merged.splitlines()
        self.assertEqual(len(lines), 2, merged)
        self.assertEqual(lines[-1], b"overseer: idle", lines)
        self.assertIsNone(mod._merge_extra_row(b"ROW\n x", "overseer: idle"))

    def test_install_without_existing_statusline_and_remove(self):
        settings_path = self.write_settings({"model": "x"})
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(settings_path.read_text())
        self.assertIn("overseer.py", data["statusLine"]["command"])
        out = self.probe(pct=20)
        self.assertIn("overseer:", out)
        self.assertNotIn("Traceback", out)
        res = self.run_cli(["install-statusline", "--uninstall"])
        self.assertEqual(res.returncode, 0, res.stderr)
        restored = json.loads(settings_path.read_text())
        self.assertEqual(restored, {"model": "x"})

    def test_install_dry_run_changes_nothing(self):
        settings_path = self.write_settings({"statusLine": {"type": "command", "command": "echo hi"}})
        before = settings_path.read_text()
        res = self.run_cli(["install-statusline", "--dry-run"])
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(settings_path.read_text(), before)
        self.assertFalse((self.config / "session-overseer" / "statusline.json").exists())

    def test_install_refresh_override_and_show_line(self):
        self.write_settings({"statusLine": {"type": "command", "command": "echo hi"}})
        res = self.run_cli(["install-statusline", "--set", "show_line=false", "--refresh", "5"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads((self.config / "settings.json").read_text())
        self.assertEqual(data["statusLine"]["refreshInterval"], 5)
        out = self.probe(pct=20, extra={"OVERSEER_STATUSLINE_LINE": "0"})
        self.assertNotIn("overseer:", out)
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("overseer:", self.probe(pct=20))

    def test_config_statusline_line_works_after_normal_install(self):
        self.write_settings({"statusLine": {"type": "command", "command": "echo hi"}})
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        self.set_config(statusline_line="false")
        self.assertNotIn("overseer:", self.probe(pct=20))
        self.set_config(statusline_line="true")
        self.assertIn("overseer:", self.probe(pct=20))

    def test_high_context_probe_alerts_in_line(self):
        self.set_config(notify="true")
        self.start()
        self.probe(pct=86)
        self.advance(301)
        out = self.probe(pct=92)
        self.assertIn("context cliff", out)

    def test_delegate_metadata_ignores_state_dir_override(self):
        self.write_settings({"statusLine": {"type": "command", "command": "echo hi"}})
        other_state = self.tmp / "other-state"
        res = self.run_cli(["install-statusline"], extra={"OVERSEER_STATE_DIR": str(other_state)})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue((self.config / "session-overseer" / "statusline.json").is_file())
        self.assertFalse((other_state / "statusline.json").exists())
        res = self.run_cli(["install-statusline", "--uninstall"], extra={"OVERSEER_STATE_DIR": str(other_state)})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse((self.config / "session-overseer" / "statusline.json").exists())

    def test_refresh_default_comes_from_config(self):
        self.set_config(statusline_refresh_seconds="7")
        self.write_settings({"statusLine": {"type": "command", "command": "echo hi"}})
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads((self.config / "settings.json").read_text())
        self.assertEqual(data["statusLine"]["refreshInterval"], 7)


class SecurityHardening(OverseerCase):
    def test_control_characters_are_stripped_from_outputs(self):
        mod = load_ov()
        evidence = "bad\x1b]52;c;x\x07\x9b31m"
        session = {"phase": "idle", "classification": "DONE",
                   "alerts": {"edit-undo": {"since": 1, "evidence": evidence}}}
        line = mod.render_line(session, mod.DEFAULTS)
        self.assertNotIn("\x1b]52", line)
        self.assertNotIn("\x07", line)
        seq = mod.terminal_sequence("api-error", evidence, mod.DEFAULTS, {})
        self.assertTrue(seq.startswith("\x1b]777;notify;"))
        self.assertEqual(seq.count("\x07"), 1)
        self.assertNotIn("\x1b]52", seq)
        seq = mod.terminal_sequence("api-error", evidence, mod.DEFAULTS,
                                    {"LC_TERMINAL": "iTerm2"})
        self.assertTrue(seq.startswith("\x1b]9;"))
        self.assertEqual(seq.count("\x07"), 1)
        self.assertNotIn("\x1b]52", seq)
        self.assertEqual(mod.sanitize_text(evidence), "bad]52;c;x31m")

    def test_untrusted_agent_and_transcript_paths_are_ignored(self):
        self.start()
        self.hook("SubagentStart", agent_id="../evil", agent_type="Explore")
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(state["subagents"], {})
        outside = self.tmp / "outside" / "main.jsonl"
        outside.parent.mkdir(parents=True)
        outside.write_text("{}\n")
        self.hook("SubagentStart", agent_id="ok1", agent_type="Explore",
                  transcript_path=str(outside))
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(state["subagents"]["ok1"]["transcript_path"], "")
        self.assertEqual(state["subagents"]["ok1"]["meta_path"], "")
        self.assertNotIn("transcript_path", state)

    def test_settings_write_aborts_when_file_changes(self):
        mod = load_ov()
        path = self.config / "settings.json"
        path.write_text(json.dumps({"model": "x"}, indent=2) + "\n")
        raw_before = path.read_text()
        path.write_text(json.dumps({"model": "y"}))
        with self.assertRaises(ValueError):
            mod._write_settings(raw_before, raw_before, path)
        self.assertEqual(json.loads(path.read_text()), {"model": "y"})

    def test_state_dir_and_lock_are_private(self):
        self.start()
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.state / "sessions").stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.state / ".lock").stat().st_mode & 0o777, 0o600)

    def test_settings_backup_rejects_symlink_collision(self):
        mod = load_ov()
        path = self.config / "settings.json"
        raw_before = json.dumps({"model": "x"}, indent=2) + "\n"
        raw_after = json.dumps(
            {"model": "x", "statusLine": {"type": "command", "command": "y"}},
            indent=2,
        ) + "\n"
        path.write_text(raw_before)
        escaped = self.tmp / "escaped.txt"
        backup = self.config / "settings.json.bak.stamp"
        backup.symlink_to(escaped)
        installer_time = mod._write_settings.__globals__["time"]
        with mock.patch.object(installer_time, "strftime", return_value="stamp"):
            result = mod._write_settings(raw_before, raw_after, path)
        self.assertEqual(result, str(self.config / "settings.json.bak.stamp-1"))
        self.assertFalse(escaped.exists())
        self.assertTrue(backup.is_symlink())
        self.assertEqual(Path(result).read_text(), raw_before)
        self.assertEqual(json.loads(path.read_text())["model"], "x")

    def test_runtime_dir_is_private_and_replaces_symlink(self):
        settings_path = self.config / "settings.json"
        settings_path.write_text(json.dumps(
            {"statusLine": {"type": "command", "command": "echo hi"}}, indent=2) + "\n")
        outside = self.tmp / "outside.py"
        outside.write_text("original\n", encoding="utf-8")
        runtime_dir = self.config / "statusline" / "session-overseer"
        runtime_dir.mkdir(parents=True)
        runtime_script = runtime_dir / "overseer.py"
        runtime_script.symlink_to(outside)
        res = self.run_cli(["install-statusline"])
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(runtime_dir.stat().st_mode & 0o777, 0o700)
        self.assertEqual((runtime_dir / "overseer_lib").stat().st_mode & 0o777, 0o700)
        self.assertFalse(runtime_script.is_symlink())
        self.assertNotEqual(runtime_script.read_bytes(), outside.read_bytes())
        self.assertEqual(outside.read_text(encoding="utf-8"), "original\n")
        self.assertTrue((runtime_dir / "overseer_lib" / "store.py").is_file())

    def test_test_only_env_hooks_require_testing_flag(self):
        mod = load_ov()
        saved = dict(os.environ)
        try:
            os.environ["OVERSEER_NOW"] = "123"
            os.environ.pop("OVERSEER_TESTING", None)
            self.assertGreater(mod.now_ts(), 1_000_000_000)
            os.environ["OVERSEER_TESTING"] = "1"
            self.assertEqual(mod.now_ts(), 123.0)
        finally:
            os.environ.clear()
            os.environ.update(saved)

    def test_notify_log_ignored_without_testing_flag(self):
        other = self.tmp / "other.log"
        self.start()
        self.hook("UserPromptSubmit", prompt="err")
        env = {"OVERSEER_TESTING": "", "OVERSEER_NOTIFY_LOG": str(other)}
        for _ in range(4):
            res = self.run_cli(["hook"], {
                "hook_event_name": "PostToolUseFailure", "session_id": "s1",
                "tool_name": "Bash", "tool_input": {"command": "x"}, "error": "boom",
            }, extra=env)
            self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse(other.exists())


if __name__ == "__main__":
    unittest.main()
