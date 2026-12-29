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

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "overseer.py"
DATA = ROOT / "tests" / "data"
BASE = 1_800_000_000.0


def load_ov():
    spec = importlib.util.spec_from_file_location("overseer_mod", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class OverseerCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="overseer-test-"))
        self.state = self.tmp / "state"
        self.config = self.tmp / "claude"
        self.config.mkdir(parents=True)
        self.notify_log = self.tmp / "notify.log"
        self.now = BASE
        self.env = dict(os.environ)
        self.env.update({
            "OVERSEER_STATE_DIR": str(self.state),
            "CLAUDE_CONFIG_DIR": str(self.config),
            "OVERSEER_NOTIFY_LOG": str(self.notify_log),
            "OVERSEER_NOW": str(self.now),
            "OVERSEER_TESTING": "1",
            "OVERSEER_NOTIFY_DISABLE": "1",
        })
        for key in list(self.env):
            if key.startswith("OVERSEER_") and key not in (
                    "OVERSEER_STATE_DIR", "OVERSEER_NOTIFY_LOG", "OVERSEER_NOW",
                    "OVERSEER_TESTING", "OVERSEER_NOTIFY_DISABLE"):
                del self.env[key]

    def tearDown(self):
        import shutil
        shutil.rmtree(self.tmp, ignore_errors=True)

    def advance(self, seconds):
        self.now += seconds
        self.env["OVERSEER_NOW"] = str(self.now)

    def run_cli(self, args, payload=None, extra=None, raw=None):
        env = dict(self.env)
        if extra:
            env.update(extra)
        text = raw if raw is not None else (json.dumps(payload) if payload is not None else None)
        return subprocess.run(
            [sys.executable, str(SCRIPT)] + list(args),
            input=text, text=True, capture_output=True, env=env, cwd=str(self.tmp),
        )

    def hook(self, event, session_id="s1", **fields):
        payload = {"hook_event_name": event, "session_id": session_id, "cwd": str(self.tmp)}
        payload.update(fields)
        res = self.run_cli(["hook"], payload)
        self.assertEqual(res.returncode, 0, res.stderr)
        out = res.stdout.strip()
        return json.loads(out) if out else {}

    def status(self, session_id="s1"):
        res = self.run_cli(["status", "--json"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        for row in data["sessions"]:
            if row["session_id"] == session_id:
                return row
        return None

    def alert_kinds(self, session_id="s1"):
        row = self.status(session_id)
        return [a["kind"] for a in (row["alerts"] if row else [])]

    def notifications(self):
        if not self.notify_log.exists():
            return []
        return [json.loads(line) for line in self.notify_log.read_text().splitlines() if line.strip()]

    def set_config(self, **values):
        args = ["config"]
        for key, value in values.items():
            args += ["--set", "%s=%s" % (key, value)]
        res = self.run_cli(args)
        self.assertEqual(res.returncode, 0, res.stderr)

    def probe(self, session_id="s1", pct=None, transcript=None, extra=None):
        payload = {"session_id": session_id}
        if pct is not None:
            payload["context_window"] = {"used_percentage": pct}
        if transcript:
            payload["transcript_path"] = transcript
        res = self.run_cli(["statusline"], payload, extra=extra)
        self.assertEqual(res.returncode, 0, res.stderr)
        return res.stdout

    def start(self, session_id="s1", **fields):
        self.hook("SessionStart", session_id, source="startup", **fields)


class HookRobustness(OverseerCase):
    def test_malformed_input_exits_zero_silent(self):
        res = self.run_cli(["hook"], raw="{not json")
        self.assertEqual(res.returncode, 0)
        self.assertEqual(res.stdout, "")
        res = self.run_cli(["hook"], raw="")
        self.assertEqual(res.returncode, 0)
        res = self.run_cli(["hook"], payload={"hook_event_name": "PostToolUse"})
        self.assertEqual(res.returncode, 0)

    def test_lifecycle_phases(self):
        self.start()
        row = self.status()
        self.assertEqual(row["phase"], "idle")
        self.hook("UserPromptSubmit", prompt="fix the widget")
        row = self.status()
        self.assertEqual(row["phase"], "working")
        self.assertEqual(row["classification"], "")
        self.hook("Notification", notification_type="agent_needs_input")
        row = self.status()
        self.assertEqual(row["phase"], "waiting-user")
        self.assertEqual(row["classification"], "WAITING-ON-USER")
        self.hook("Stop")
        row = self.status()
        self.assertEqual(row["phase"], "idle")
        self.assertEqual(row["classification"], "DONE")
        self.hook("SessionEnd")
        self.assertEqual(self.status()["phase"], "ended")


class StallDetection(OverseerCase):
    def test_stall_while_thinking_with_cooldown(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.advance(901)
        res = self.run_cli(["check"])
        self.assertIn("stalled", res.stdout)
        self.assertEqual(self.alert_kinds(), ["stall"])
        self.assertEqual(len(self.notifications()), 1)
        self.advance(10)
        self.run_cli(["check"])
        self.assertEqual(len(self.notifications()), 1)
        self.advance(1800)
        self.run_cli(["check"])
        self.assertEqual(len(self.notifications()), 2)

    def test_transcript_mtime_postpones_stall(self):
        self.start()
        transcript = self.config / "projects" / "p" / "main.jsonl"
        transcript.parent.mkdir(parents=True)
        transcript.write_text("{}\n")
        self.hook("UserPromptSubmit", prompt="work", transcript_path=str(transcript))
        os.utime(transcript, (self.now + 800, self.now + 800))
        self.advance(1000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])
        self.advance(701)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["stall"])

    def test_pending_tool_uses_longer_limit(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="run")
        self.hook("PreToolUse", tool_name="Bash", tool_input={"command": "sleep 9999"})
        self.advance(1000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])
        self.advance(801)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["stall"])
        self.assertIn("Bash", (self.status()["alerts"][0]["evidence"]))

    def test_post_tool_clears_pending_tool(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="run")
        self.hook("PreToolUse", tool_name="Bash", tool_input={"command": "true"})
        self.hook("PostToolUse", tool_name="Bash", tool_input={"command": "true"}, tool_response={})
        self.advance(901)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["stall"])

    def test_idle_session_never_stalls(self):
        self.start()
        self.advance(100000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])


class LoopDetectors(OverseerCase):
    def test_edit_undo_cycle(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="edit")
        file_path = str(self.tmp / "a.py")
        edits = [("A", "B"), ("B", "A"), ("A", "B"), ("B", "A")]
        last = {}
        for old, new in edits:
            last = self.hook("PostToolUse", tool_name="Edit",
                             tool_input={"file_path": file_path, "old_string": old, "new_string": new})
        self.assertEqual(self.alert_kinds(), ["edit-undo"])
        self.assertIn("terminalSequence", last)
        self.assertTrue(last["terminalSequence"].startswith("\x1b]777;notify;"))
        self.assertIn("edit-undo loop", last["systemMessage"])

    def test_edits_without_revert_do_not_alert(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="edit")
        file_path = str(self.tmp / "b.py")
        for pair in [("A", "B"), ("B", "C"), ("C", "D"), ("D", "E")]:
            self.hook("PostToolUse", tool_name="Edit",
                      tool_input={"file_path": file_path, "old_string": pair[0], "new_string": pair[1]})
        self.assertEqual(self.alert_kinds(), [])

    def test_grep_spiral(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="search")
        last = {}
        for _ in range(3):
            last = self.hook("PostToolUse", tool_name="Grep", tool_input={"pattern": "Foo", "path": "."})
            self.assertEqual(self.alert_kinds(), [])
        last = self.hook("PostToolUse", tool_name="Grep", tool_input={"pattern": "foo", "path": "."})
        self.assertEqual(self.alert_kinds(), ["grep-spiral"])
        self.assertIn("terminalSequence", last)

    def test_permission_hammer(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="perm")
        for i in range(2):
            out = self.hook("PermissionDenied", tool_name="Bash", tool_input={"command": "rm -rf build"})
            self.assertEqual(out, {})
        self.hook("PermissionDenied", tool_name="Bash", tool_input={"command": "rm -rf build"})
        self.assertEqual(self.alert_kinds(), ["permission-hammer"])

    def test_error_cascade(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="err")
        for i in range(3):
            self.hook("PostToolUseFailure", tool_name="Bash", tool_input={"command": "x"},
                      error="exit status 1")
        self.assertEqual(self.alert_kinds(), [])
        self.hook("PostToolUseFailure", tool_name="Bash", tool_input={"command": "x"},
                  error="exit status 1")
        self.assertEqual(self.alert_kinds(), ["error-cascade"])

    def test_success_resets_error_streak(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="err")
        for i in range(3):
            self.hook("PostToolUseFailure", tool_name="Bash", tool_input={"command": "x"}, error="boom")
        self.hook("PostToolUse", tool_name="Bash", tool_input={"command": "x"}, tool_response={})
        self.hook("PostToolUseFailure", tool_name="Bash", tool_input={"command": "x"}, error="boom")
        self.assertEqual(self.alert_kinds(), [])


class ContextAndCompact(OverseerCase):
    def test_context_cliff_and_postcompact_clears(self):
        self.start()
        self.probe(pct=90)
        self.advance(200)
        out = self.probe(pct=91)
        self.assertEqual(self.alert_kinds(), [])
        self.advance(101)
        out = self.probe(pct=92)
        self.assertIn("context cliff", out)
        self.assertEqual(self.alert_kinds(), ["context-cliff"])
        self.hook("PostCompact")
        self.probe(pct=40)
        self.assertEqual(self.alert_kinds(), [])
        self.assertNotIn("context cliff", self.probe(pct=40))

    def test_compact_hang_and_resolution(self):
        self.start()
        self.hook("PreCompact", trigger="auto")
        self.advance(601)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["compact-hang"])
        self.hook("PostCompact")
        self.assertEqual(self.alert_kinds(), [])

    def test_compact_hang_clears_on_new_turn_or_session_end(self):
        self.start()
        self.hook("PreCompact", trigger="auto")
        self.advance(601)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["compact-hang"])
        self.hook("UserPromptSubmit", prompt="continue")
        self.assertEqual(self.alert_kinds(), [])
        self.hook("PreCompact", trigger="auto")
        self.advance(601)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["compact-hang"])
        self.hook("SessionEnd")
        self.assertEqual(self.alert_kinds(), [])

    def test_postcompact_within_window_is_fine(self):
        self.start()
        self.hook("PreCompact", trigger="auto")
        self.advance(30)
        self.hook("PostCompact")
        self.advance(700)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])

    def test_quota_error_is_not_an_anomaly(self):
        self.start()
        self.hook("StopFailure", error="rate_limit_error: Usage limit reached, resets at 10am")
        row = self.status()
        self.assertEqual(row["phase"], "waiting-quota")
        self.assertEqual(self.alert_kinds(), [])

    def test_server_errors_cascade(self):
        self.start()
        self.hook("StopFailure", error="server_error: overloaded")
        self.assertEqual(self.alert_kinds(), [])
        self.advance(10)
        self.hook("StopFailure", error="server_error: overloaded")
        self.assertEqual(self.alert_kinds(), ["api-error"])
        self.hook("UserPromptSubmit", prompt="retry")
        self.assertEqual(self.alert_kinds(), [])


class SubagentDetection(OverseerCase):
    def test_subagent_transcript_file_layout_and_stall(self):
        main = self.config / "projects" / "p" / "s1.jsonl"
        main.parent.mkdir(parents=True)
        main.write_text("{}\n")
        self.start(transcript_path=str(main))
        self.hook("UserPromptSubmit", prompt="delegate", transcript_path=str(main))
        self.hook("SubagentStart", agent_id="abc123", agent_type="general-purpose")
        agent_file = main.parent / "s1" / "subagents" / "agent-abc123.jsonl"
        agent_file.parent.mkdir(parents=True)
        agent_file.write_text("{}\n")
        os.utime(agent_file, (self.now + 500, self.now + 500))
        self.advance(1000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])
        self.advance(401)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["subagent-stall"])
        self.assertIn("general-purpose", self.status()["alerts"][0]["evidence"])
        self.hook("SubagentStop", agent_id="abc123")
        self.assertEqual(self.alert_kinds(), [])

    def test_main_waits_on_active_subagent_without_stalling(self):
        main = self.config / "projects" / "p" / "s1.jsonl"
        main.parent.mkdir(parents=True)
        main.write_text("{}\n")
        self.start(transcript_path=str(main))
        self.hook("UserPromptSubmit", prompt="delegate", transcript_path=str(main))
        self.hook("SubagentStart", agent_id="xyz", agent_type="Explore")
        agent_file = main.parent / "s1" / "subagents" / "agent-xyz.jsonl"
        agent_file.parent.mkdir(parents=True)
        agent_file.write_text("{}\n")
        os.utime(agent_file, (self.now + 700, self.now + 700))
        self.advance(1000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])

    def test_late_subagent_stop_does_not_reopen_completed_turn(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.hook("Stop")
        self.assertEqual(self.status()["phase"], "idle")
        self.hook("SubagentStop", agent_id="late")
        self.assertEqual(self.status()["phase"], "idle")
        self.advance(1000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])

    def test_new_prompt_stops_active_subagents_without_subagent_stop(self):
        main = self.config / "projects" / "p" / "s1.jsonl"
        main.parent.mkdir(parents=True)
        main.write_text("{}\n")
        self.start(transcript_path=str(main))
        self.hook("UserPromptSubmit", prompt="delegate", transcript_path=str(main))
        self.hook("SubagentStart", agent_id="lost", agent_type="Explore")
        self.advance(1000)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["subagent-stall"])
        self.hook("UserPromptSubmit", prompt="next task")
        self.assertEqual(self.alert_kinds(), [])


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
        self.assertIn("error cascade", out["systemMessage"])
        entries = self.notifications()
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]["kind"], "error-cascade")
        self.assertEqual(entries[0]["session_id"], "s1")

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
        self.probe(pct=90)
        self.advance(301)
        out = self.probe(pct=95)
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
        seq = mod.terminal_sequence("api-error", evidence, mod.DEFAULTS)
        self.assertTrue(seq.startswith("\x1b]777;notify;"))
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
        env = {"OVERSEER_TESTING": "", "OVERSEER_NOTIFY_LOG": str(other),
               "OVERSEER_NOTIFY": "0"}
        for _ in range(4):
            res = self.run_cli(["hook"], {
                "hook_event_name": "PostToolUseFailure", "session_id": "s1",
                "tool_name": "Bash", "tool_input": {"command": "x"}, "error": "boom",
            }, extra=env)
            self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse(other.exists())


class HostPayloadFixtures(OverseerCase):
    """Payload shapes follow the official hooks/statusline docs (checked 2026-12-29)."""

    def fixture(self, name):
        return json.loads((DATA / name).read_text(encoding="utf-8"))

    def test_notification_fixtures_set_waiting_user(self):
        self.start()
        self.hook("Notification", **{k: v for k, v in self.fixture("notification-idle-prompt.json").items()
                                     if k not in ("hook_event_name", "session_id", "cwd")})
        row = self.status()
        self.assertEqual(row["phase"], "waiting-user")
        self.assertEqual(row["classification"], "WAITING-ON-USER")
        self.hook("Notification", **{k: v for k, v in self.fixture("notification-agent-needs-input.json").items()
                                     if k not in ("hook_event_name", "session_id", "cwd")})
        row = self.status()
        self.assertEqual(row["phase"], "waiting-user")
        self.assertEqual(row["classification"], "WAITING-ON-USER")

    def test_stop_failure_rate_limit_fixture_is_not_an_anomaly(self):
        self.start()
        payload = self.fixture("stop-failure-rate-limit.json")
        res = self.run_cli(["hook"], payload)
        self.assertEqual(res.returncode, 0, res.stderr)
        row = self.status(payload["session_id"])
        self.assertEqual(row["phase"], "waiting-quota")
        self.assertEqual(row["classification"], "WAITING-ON-QUOTA")
        self.assertEqual(row["alerts"], [])

    def test_stop_failure_quota_text_in_error_details_is_not_an_api_error(self):
        self.start()
        for _ in range(2):
            self.hook("StopFailure", error="unknown",
                      error_details="Usage limit reached; resets at 10am")
        row = self.status()
        self.assertEqual(row["phase"], "waiting-quota")
        self.assertEqual(row["alerts"], [])

    def test_stop_failure_server_error_fixture_cascades(self):
        self.start()
        payload = self.fixture("stop-failure-server-error.json")
        self.run_cli(["hook"], payload)
        row = self.status(payload["session_id"])
        self.assertEqual(row["classification"], "ERROR")
        self.advance(10)
        self.run_cli(["hook"], payload)
        row = self.status(payload["session_id"])
        self.assertIn("api-error", [a["kind"] for a in row["alerts"]])

    def test_subagent_start_fixture_handles_prefixed_and_bare_agent_id(self):
        main = self.config / "projects" / "p" / "abc123.jsonl"
        main.parent.mkdir(parents=True)
        main.write_text("{}\n")
        self.start("abc123", transcript_path=str(main))
        payload = self.fixture("subagent-start.json")
        payload["transcript_path"] = str(main)
        self.run_cli(["hook"], payload)
        state = json.loads((self.state / "sessions" / "abc123.json").read_text())
        agent = state["subagents"]["agent-abc123"]
        self.assertEqual(agent["agent_type"], "Explore")
        self.assertTrue(agent["transcript_path"].endswith("/abc123/subagents/agent-abc123.jsonl"))
        stop = self.fixture("subagent-stop.json")
        stop["transcript_path"] = str(main)
        self.run_cli(["hook"], stop)
        state = json.loads((self.state / "sessions" / "abc123.json").read_text())
        self.assertIsNotNone(state["subagents"]["agent-abc123"]["stopped_at"])

    def test_post_compact_fixture_clears_compact_hang(self):
        self.start()
        self.hook("PreCompact", trigger="auto")
        self.advance(601)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), ["compact-hang"])
        payload = self.fixture("post-compact.json")
        payload["session_id"] = "s1"
        self.run_cli(["hook"], payload)
        self.assertEqual(self.alert_kinds(), [])

    def test_statusline_high_context_fixture(self):
        payload = self.fixture("statusline-high-context.json")
        res = self.run_cli(["statusline"], payload)
        self.assertEqual(res.returncode, 0, res.stderr)
        row = self.status(payload["session_id"])
        self.assertEqual(row["context_used_pct"], 92)
        self.assertEqual(row["cwd"], "/Users/haohao/project")


class ContractAlignment(unittest.TestCase):
    def test_hooks_json_events_match_apply_event(self):
        hooks = json.loads((ROOT / "hooks" / "hooks.json").read_text(encoding="utf-8"))["hooks"]
        source = SCRIPT.read_text(encoding="utf-8")
        handled = set(re.findall(r'event == "([A-Za-z]+)"', source))
        self.assertEqual(set(hooks), handled)
        self.assertIn("%d command hooks" % len(hooks), (ROOT / "CLAUDE.md").read_text(encoding="utf-8"))

    def test_readme_names_every_config_key(self):
        ov = load_ov()
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        missing = [key for key in ov.DEFAULTS if key not in readme]
        self.assertEqual(missing, [])

    def test_runtime_rel_matches_installer_self_detection(self):
        ov = load_ov()
        rel = "/".join(ov.RUNTIME_REL) + "/overseer.py"
        cmd = "python3 /home/u/.claude/%s statusline" % rel
        self.assertTrue(ov._is_our_command(cmd))
        self.assertFalse(ov._is_our_command("python3 /home/u/.claude/statusline/other/x.py"))


class StateSchema(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="overseer-state-"))
        self.state = self.tmp / "state"
        self.env = dict(os.environ, OVERSEER_STATE_DIR=str(self.state),
                        OVERSEER_NOW=str(BASE), OVERSEER_NOTIFY_DISABLE="1")

    def tearDown(self):
        import shutil
        shutil.rmtree(self.tmp, ignore_errors=True)

    def hook(self, event, **fields):
        payload = {"hook_event_name": event, "session_id": "old1", "cwd": str(self.tmp)}
        payload.update(fields)
        res = subprocess.run([sys.executable, str(SCRIPT), "hook"], input=json.dumps(payload),
                             text=True, capture_output=True, env=self.env)
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_legacy_state_without_version_is_migrated(self):
        (self.state / "sessions").mkdir(parents=True)
        legacy = {"session_id": "old1", "phase": "working", "last_event_at": BASE - 5,
                  "tools": [], "denials": [], "alerts": {}}
        (self.state / "sessions" / "old1.json").write_text(json.dumps(legacy))
        self.hook("UserPromptSubmit", prompt="hello")
        saved = json.loads((self.state / "sessions" / "old1.json").read_text())
        self.assertEqual(saved["schema_version"], 1)
        self.assertEqual(saved["phase"], "working")
        for key in ("subagents", "notify_memory", "stop_failures", "wake", "unattended"):
            self.assertIn(key, saved)

    def test_unknown_future_version_is_discarded(self):
        (self.state / "sessions").mkdir(parents=True)
        future = {"schema_version": 999, "session_id": "old1", "phase": "working", "alerts": {"stall": {"since": 1}}}
        (self.state / "sessions" / "old1.json").write_text(json.dumps(future))
        self.hook("UserPromptSubmit", prompt="fresh")
        saved = json.loads((self.state / "sessions" / "old1.json").read_text())
        self.assertEqual(saved["schema_version"], 1)
        self.assertEqual(saved["alerts"], {})
        self.assertEqual(saved["last_user_prompt"], "fresh")

    def test_late_subagent_stop_state_is_repaired_on_load(self):
        (self.state / "sessions").mkdir(parents=True)
        broken = {"schema_version": 1, "session_id": "old1", "phase": "working",
                  "classification": "DONE", "last_event": "SubagentStop",
                  "last_event_at": BASE - 1000, "alerts": {"stall": {"since": BASE - 10}}}
        (self.state / "sessions" / "old1.json").write_text(json.dumps(broken))
        res = subprocess.run([sys.executable, str(SCRIPT), "status", "--json"],
                             text=True, capture_output=True, env=self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        row = json.loads(res.stdout)["sessions"][0]
        self.assertEqual(row["phase"], "idle")

    def test_status_skips_invalid_phase_from_old_file(self):
        (self.state / "sessions").mkdir(parents=True)
        bad = {"schema_version": 1, "session_id": "old1", "phase": "bogus", "classification": "NOPE"}
        (self.state / "sessions" / "old1.json").write_text(json.dumps(bad))
        res = subprocess.run([sys.executable, str(SCRIPT), "status", "--json"],
                             text=True, capture_output=True, env=self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        row = json.loads(res.stdout)["sessions"][0]
        self.assertEqual(row["phase"], "idle")
        self.assertEqual(row["classification"], "DONE")


if __name__ == "__main__":
    unittest.main()
