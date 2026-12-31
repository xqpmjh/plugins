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

class WakePolicy(OverseerCase):
    def arm_error_cascade(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="finish the migration")
        for _ in range(4):
            self.hook("PostToolUseFailure", tool_name="Bash", tool_input={"command": "x"}, error="boom")

    def test_not_unattended_never_wakes(self):
        self.arm_error_cascade()
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"},
                           extra={"OVERSEER_WAKE": "1"})
        self.assertEqual(res.stdout.strip(), "")

    def test_unattended_wake_respects_caps_and_day(self):
        env = {"OVERSEER_WAKE": "1", "OVERSEER_UNATTENDED": "1", "OVERSEER_NOTIFY": "0"}
        res = self.run_cli(["hook"], {"hook_event_name": "SessionStart", "session_id": "s1",
                                      "source": "startup"}, extra=env)
        self.assertEqual(res.returncode, 0)
        res = self.run_cli(["hook"], {"hook_event_name": "UserPromptSubmit", "session_id": "s1",
                                      "prompt": "finish the migration"}, extra=env)
        for _ in range(4):
            self.run_cli(["hook"], {"hook_event_name": "PostToolUseFailure", "session_id": "s1",
                                    "tool_name": "Bash", "tool_input": {"command": "x"},
                                    "error": "boom"}, extra=env)
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        out = json.loads(res.stdout)
        self.assertEqual(out["decision"], "block")
        self.assertIn("finish the migration", out["reason"])
        # Per-window cap: one wake per 3h.
        self.advance(60)
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertNotIn('"decision"', res.stdout)
        # Second wake after the window, same day.
        self.advance(3 * 3600)
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertEqual(json.loads(res.stdout)["decision"], "block")
        # Daily cap is 2.
        self.advance(3 * 3600)
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertNotIn('"decision"', res.stdout)
        # Next local day allows another wake.
        lt = time.localtime(self.now)
        next_midnight = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday + 1, 0, 0, 0, 0, 0, -1))
        self.advance(max(1, next_midnight - self.now + 60))
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertEqual(json.loads(res.stdout)["decision"], "block")

    def test_backoff_and_round_cap(self):
        env = {"OVERSEER_WAKE": "1", "OVERSEER_UNATTENDED": "1", "OVERSEER_NOTIFY": "0",
               "OVERSEER_WAKE_MAX_PER_WINDOW": "5", "OVERSEER_WAKE_MAX_PER_DAY": "10",
               "OVERSEER_WAKE_BACKOFF_BASE_SECONDS": "60"}
        self.run_cli(["hook"], {"hook_event_name": "SessionStart", "session_id": "s1",
                                "source": "startup"}, extra=env)
        self.run_cli(["hook"], {"hook_event_name": "UserPromptSubmit", "session_id": "s1",
                                "prompt": "go"}, extra=env)
        for _ in range(4):
            self.run_cli(["hook"], {"hook_event_name": "PostToolUseFailure", "session_id": "s1",
                                    "tool_name": "Bash", "tool_input": {"command": "x"},
                                    "error": "boom"}, extra=env)
        r1 = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertEqual(json.loads(r1.stdout)["decision"], "block")
        self.advance(30)
        r2 = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertNotIn('"decision"', r2.stdout)
        self.advance(40)
        r3 = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertEqual(json.loads(r3.stdout)["decision"], "block")
        # Next gap doubles to 120s.
        self.advance(60)
        r4 = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertNotIn('"decision"', r4.stdout)
        self.advance(70)
        r5 = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertEqual(json.loads(r5.stdout)["decision"], "block")
        # Round cap is 5: keep advancing until 5 wakes, then no more.
        for _ in range(10):
            self.advance(3600)
            self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(len(state["wake"]["times"]), 5)
        self.assertTrue(self.status()["alerts"])

    def test_loop_alerts_do_not_auto_wake(self):
        env = {"OVERSEER_WAKE": "1", "OVERSEER_UNATTENDED": "1", "OVERSEER_NOTIFY": "0"}
        self.run_cli(["hook"], {"hook_event_name": "SessionStart", "session_id": "s1",
                                "source": "startup"}, extra=env)
        self.run_cli(["hook"], {"hook_event_name": "UserPromptSubmit", "session_id": "s1",
                                "prompt": "search"}, extra=env)
        for _ in range(4):
            self.run_cli(["hook"], {"hook_event_name": "PostToolUse", "session_id": "s1",
                                    "tool_name": "Grep", "tool_input": {"pattern": "x"}}, extra=env)
        self.assertIn("grep-spiral", self.alert_kinds())
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertNotIn('"decision"', res.stdout)

    def test_wake_globally_off_by_default(self):
        env = {"OVERSEER_UNATTENDED": "1", "OVERSEER_NOTIFY": "0"}
        self.run_cli(["hook"], {"hook_event_name": "SessionStart", "session_id": "s1",
                                "source": "startup"}, extra=env)
        self.run_cli(["hook"], {"hook_event_name": "UserPromptSubmit", "session_id": "s1",
                                "prompt": "go"}, extra=env)
        for _ in range(4):
            self.run_cli(["hook"], {"hook_event_name": "PostToolUseFailure", "session_id": "s1",
                                    "tool_name": "Bash", "tool_input": {"command": "x"},
                                    "error": "boom"}, extra=env)
        res = self.run_cli(["hook"], {"hook_event_name": "Stop", "session_id": "s1"}, extra=env)
        self.assertEqual(res.stdout.strip(), "")


class Notifications(OverseerCase):
    def test_notify_disabled_still_tracks_alert(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.advance(901)
        self.probe(pct=20, extra={"OVERSEER_NOTIFY": "0"})
        self.assertEqual(self.alert_kinds(), ["stall"])
        self.assertEqual(self.notifications(), [])
        row = self.status()
        self.assertEqual(row["alerts"][0]["count"], 0)

    def test_notify_enabled_emits_log_and_terminal_sequence(self):
        self.set_config(notify="true")
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        for _ in range(3):
            out = self.hook("PostToolUseFailure", tool_name="Bash",
                            tool_input={"command": "x"}, error="boom")
            self.assertEqual(out, {})
        out = self.hook("PostToolUseFailure", tool_name="Bash",
                        tool_input={"command": "x"}, error="boom")
        self.assertIn("terminalSequence", out)
        self.assertTrue(out["terminalSequence"].startswith("\x1b]777;notify;"))
        self.assertIn("error cascade", out["systemMessage"])
        entries = self.notifications()
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]["kind"], "error-cascade")
        self.assertEqual(entries[0]["session_id"], "s1")
        self.assertEqual(entries[0]["title"], "overseer: error cascade")
        self.assertIn(" — ", entries[0]["body"])

    def test_iterm2_hook_uses_osc9_notification(self):
        self.set_config(notify="true")
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        payload = {"hook_event_name": "PostToolUseFailure", "session_id": "s1",
                   "tool_name": "Bash", "tool_input": {"command": "x"}, "error": "boom"}
        for _ in range(4):
            res = self.run_cli(["hook"], payload, extra={"LC_TERMINAL": "iTerm2"})
        out = json.loads(res.stdout)
        self.assertTrue(out["terminalSequence"].startswith(
            "\x1b]9;session-overseer: error cascade: "))
        self.assertIn("error cascade", out["systemMessage"])

    def test_watchdog_stale_alert(self):
        self.start()
        self.probe(pct=10)
        (self.config / "session-overseer").mkdir(parents=True, exist_ok=True)
        (self.config / "session-overseer" / "statusline.json").write_text(json.dumps({"delegate": None}))
        self.advance(18001)
        self.run_cli(["hook"], {"hook_event_name": "UserPromptSubmit",
                                "session_id": "s1", "prompt": "hello"})
        row = self.status()
        self.assertIn("watchdog-stale", [a["kind"] for a in row["alerts"]])


class NotificationCooldown(OverseerCase):
    def fail_four(self):
        out = {}
        for _ in range(4):
            payload = {"hook_event_name": "PostToolUseFailure", "session_id": "s1",
                       "cwd": str(self.tmp), "tool_name": "Bash",
                       "tool_input": {"command": "false"}, "error": "boom"}
            res = self.run_cli(["hook"], payload)
            self.assertEqual(res.returncode, 0, res.stderr)
            out = json.loads(res.stdout) if res.stdout.strip() else {}
        return out

    def test_critical_alert_uses_300_second_cooldown(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.advance(901)
        self.run_cli(["check"])
        self.assertEqual(len(self.notifications()), 1)
        self.advance(299)
        self.run_cli(["check"])
        self.assertEqual(len(self.notifications()), 1)
        self.advance(1)
        self.run_cli(["check"])
        self.assertEqual(len(self.notifications()), 2)

    def test_normal_alert_uses_1800_second_cooldown(self):
        self.start()
        self.probe(pct=86)
        self.advance(301)
        self.probe(pct=86)
        self.assertEqual(self.alert_kinds(), ["context-cliff"])
        self.assertEqual(len(self.notifications()), 1)
        self.advance(299)
        self.probe(pct=86)
        self.assertEqual(len(self.notifications()), 1)
        self.advance(1501)
        self.probe(pct=86)
        self.assertEqual(len(self.notifications()), 2)

    def test_new_episode_after_rearm_notifies_again(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.fail_four()
        self.assertEqual(len(self.notifications()), 1)
        self.hook("PostToolUse", tool_name="Bash",
                  tool_input={"command": "true"}, tool_response={})
        self.assertEqual(self.alert_kinds(), [])
        self.advance(60)
        out = self.fail_four()
        self.assertEqual(len(self.notifications()), 2)
        self.assertIn("terminalSequence", out)

    def test_new_episode_inside_rearm_is_suppressed_then_retried(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.fail_four()
        self.hook("PostToolUse", tool_name="Bash",
                  tool_input={"command": "true"}, tool_response={})
        self.advance(30)
        out = self.fail_four()
        self.assertEqual(len(self.notifications()), 1)
        self.assertNotIn("terminalSequence", out)
        self.advance(30)
        self.run_cli(["check"])
        self.assertEqual(len(self.notifications()), 2)

    def test_hook_returns_all_new_alerts_in_severity_order(self):
        self.set_config(notify="false")
        self.start()
        self.hook("UserPromptSubmit", prompt="edit")
        path = str(self.tmp / "a.py")
        for old, new in [("A", "B"), ("B", "A"), ("A", "B"), ("B", "A")]:
            self.hook("PostToolUse", tool_name="Edit", tool_input={
                "file_path": path, "old_string": old, "new_string": new})
        self.probe(pct=99)
        self.set_config(notify="true")
        res = self.run_cli(["hook"], {
            "hook_event_name": "PostToolUse", "session_id": "s1", "cwd": str(self.tmp),
            "tool_name": "Bash", "tool_input": {"command": "true"},
        }, extra={"LC_TERMINAL": "iTerm2"})
        self.assertEqual(res.returncode, 0, res.stderr)
        out = json.loads(res.stdout)
        seq = out["terminalSequence"]
        self.assertTrue(seq.startswith("\x1b]9;session-overseer: context critical: "))
        self.assertIn("\x1b]9;session-overseer: edit-undo loop: ", seq)
        self.assertLess(seq.index("context critical"), seq.index("edit-undo loop"))
        self.assertIn("context critical", out["systemMessage"])
        self.assertIn("edit-undo loop", out["systemMessage"])
        self.assertEqual(len(self.notifications()), 2)


class NotificationPolicy(unittest.TestCase):
    def setUp(self):
        load_ov()
        from overseer_lib import notify
        self.notify = notify

    def test_desktop_backend_selection_and_terminal_default(self):
        self.assertEqual(self.notify.desktop_backend("darwin", ""), "osascript")
        self.assertEqual(self.notify.desktop_backend("linux", "/bin/notify-send"),
                         "notify-send")
        self.assertEqual(self.notify.desktop_backend("linux", ""), "none")
        self.assertEqual(self.notify.terminal_backend({}), "osc777")
        self.assertEqual(self.notify.terminal_backend({"TERM_PROGRAM": "tmux"}), "osc777")
        self.assertEqual(self.notify.terminal_backend({"LC_TERMINAL": "iTerm2"}), "osc9")
        self.assertEqual(self.notify.terminal_backend({"TERM_PROGRAM": "iTerm.app"}), "osc9")
        iterm = {"LC_TERMINAL": "iTerm2"}
        self.assertFalse(self.notify.channel_uses_desktop("hook", iterm))
        self.assertTrue(self.notify.channel_uses_desktop("probe", iterm))
        self.assertTrue(self.notify.channel_uses_desktop("hook", {}))

    def test_hook_iterm2_skips_desktop_but_probe_keeps_it(self):
        from overseer_lib import store
        cfg = dict(store.DEFAULTS)
        cfg["notify"] = True
        env = {"LC_TERMINAL": "iTerm2", "TERM_PROGRAM": "tmux",
               "OVERSEER_NOTIFY_DISABLE": "", "OVERSEER_NOTIFY_LOG": ""}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(store, "_desktop_notify") as desktop:
            store.emit_notification({"session_id": "s1"}, "stall", "ev", "fix",
                                    cfg, 1.0, channel="hook")
            desktop.assert_not_called()
            store.emit_notification({"session_id": "s1"}, "stall", "ev", "fix",
                                    cfg, 1.0, channel="probe")
            desktop.assert_called_once()
            desktop.reset_mock()
            with mock.patch.dict(os.environ, {"LC_TERMINAL": "", "TERM_PROGRAM": ""}):
                store.emit_notification({"session_id": "s1"}, "stall", "ev", "fix",
                                        cfg, 1.0, channel="hook")
            desktop.assert_called_once()

    def test_message_text_matches_desktop_and_terminal_formats(self):
        title, body = self.notify.desktop_message(
            "api-error", "ev\x1b;id\x07", "fix", "en")
        self.assertEqual(title, "overseer: api errors")
        self.assertEqual(body, "ev;id — fix")
        title, body = self.notify.desktop_message(
            "api-error", "ev", "fix", "zh")
        self.assertEqual(title, "监军: API 连续错误")
        self.assertEqual(body, "ev — fix")
        self.assertEqual(self.notify.desktop_message("new-kind", "ev", "fix", "en"),
                         ("overseer: new-kind", "ev — fix"))
        self.assertEqual(
            self.notify.terminal_sequence("api-error", "bad;thing\x07", {"lang": "en"}, {}),
            "\x1b]777;notify;session-overseer: api errors;bad,thing\x07")
        self.assertEqual(
            self.notify.terminal_sequence("api-error", "bad", {"lang": "zh"}, {}),
            "\x1b]777;notify;session-overseer: API 连续错误;bad\x07")
        iterm = {"LC_TERMINAL": "iTerm2"}
        self.assertEqual(
            self.notify.terminal_sequence("api-error", "bad;thing\x07", {"lang": "en"}, iterm),
            "\x1b]9;session-overseer: api errors: bad,thing\x07")
        self.assertEqual(
            self.notify.terminal_sequence("api-error", "bad", {"lang": "zh"}, iterm),
            "\x1b]9;session-overseer: API 连续错误: bad\x07")


if __name__ == "__main__":
    unittest.main()
