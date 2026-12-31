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

from overseer_test_base import BASE, DATA, OverseerCase, ROOT, SCRIPT, load_ov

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
        self.assertEqual(row["model_id"], "claude-sonnet-5-5")
        self.assertEqual(row["context_window_size"], 200000)
        self.assertEqual(row["cwd"], "/Users/haohao/project")


class ContractAlignment(unittest.TestCase):
    def test_hooks_json_events_match_apply_event(self):
        hooks = json.loads((ROOT / "hooks" / "hooks.json").read_text(encoding="utf-8"))["hooks"]
        source = "\n".join(path.read_text(encoding="utf-8")
                            for path in sorted(SCRIPT.parent.rglob("*.py")))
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


class StateTransitions(unittest.TestCase):
    START_STATES = (
        ("working", ""),
        ("idle", "DONE"),
        ("idle", "STOPPED-MID-TASK"),
        ("idle", "ERROR"),
        ("waiting-user", "WAITING-ON-USER"),
        ("waiting-quota", "WAITING-ON-QUOTA"),
        ("ended", "DONE"),
    )

    def setUp(self):
        self.ov = load_ov()
        from overseer_lib import constants, hooks, store
        self.constants = constants
        self.hooks = hooks
        self.store = store

    def apply(self, event, starting, payload=None, **extra):
        session = self.store._new_session("s1", BASE)
        session.update({"last_event_at": BASE, "failure_streak": 0,
                        "stop_failures": [], "subagents": {}})
        session["phase"], session["classification"] = starting
        session.update(extra)
        data = {"session_id": "s1", "cwd": "/tmp/project"}
        data.update(payload or {})
        self.hooks._apply_event(session, data, event, BASE + 10, self.ov.DEFAULTS)
        return session

    def assert_valid(self, session):
        phase = session["phase"]
        classification = session["classification"]
        self.assertIn(phase, self.constants.PHASES)
        self.assertIn(classification, ("",) + self.constants.CLASSIFICATIONS)
        if phase == "working":
            self.assertEqual(classification, "")

    def test_compact_events_preserve_state_for_every_starting_state(self):
        for start in self.START_STATES:
            for event in ("PreCompact", "PostCompact"):
                session = self.apply(event, start)
                self.assertEqual((session["phase"], session["classification"]), start,
                                 (event, start))

    def test_preserving_events_leave_state_unchanged(self):
        for start in self.START_STATES:
            session = self.apply("PermissionDenied", start,
                                 {"tool_name": "Bash", "tool_input": {"command": "x"}})
            self.assertEqual((session["phase"], session["classification"]), start)

    def test_state_invariants_hold_for_all_event_and_start_pairs(self):
        cases = [
            ("SessionStart", {"source": "startup"}),
            ("UserPromptSubmit", {"prompt": "work"}),
            ("PreToolUse", {"tool_name": "Bash", "tool_input": {"command": "x"}}),
            ("PostToolUse", {"tool_name": "Bash", "tool_input": {"command": "x"}}),
            ("PostToolUseFailure", {"tool_name": "Bash", "tool_input": {"command": "x"},
                                    "error": "boom"}),
            ("PermissionDenied", {"tool_name": "Bash", "tool_input": {"command": "x"}}),
            ("Notification", {"notification_type": "idle_prompt"}),
            ("Notification", {"notification_type": "agent_completed"}),
            ("Notification", {"notification_type": "quota_auto_resume_stale"}),
            ("Stop", {}),
            ("SubagentStart", {"agent_id": "a1", "agent_type": "Explore"}),
            ("SubagentStop", {"agent_id": "a1"}),
            ("PreCompact", {}),
            ("PostCompact", {}),
            ("StopFailure", {"error": "rate_limit 429 resets at 10am"}),
            ("StopFailure", {"error": "server error"}),
            ("SessionEnd", {}),
        ]
        for event, payload in cases:
            for start in self.START_STATES:
                session = self.apply(event, start, payload)
                self.assert_valid(session)

    def test_explicit_state_changes(self):
        for start in self.START_STATES:
            session = self.apply("SessionStart", start, {"source": "startup"})
            self.assertEqual((session["phase"], session["classification"]), ("idle", "DONE"))
            for event, payload in (
                    ("UserPromptSubmit", {"prompt": "work"}),
                    ("PreToolUse", {"tool_name": "Bash"}),
                    ("PostToolUse", {"tool_name": "Bash"}),
                    ("PostToolUseFailure", {"tool_name": "Bash", "error": "boom"}),
                    ("SubagentStart", {"agent_id": "a1", "agent_type": "Explore"})):
                session = self.apply(event, start, payload)
                self.assertEqual((session["phase"], session["classification"]),
                                 ("working", ""), (event, start))
            session = self.apply("Notification", start, {"notification_type": "idle_prompt"})
            self.assertEqual((session["phase"], session["classification"]),
                             ("waiting-user", "WAITING-ON-USER"))
            session = self.apply("Notification", start, {"notification_type": "agent_completed"})
            self.assertEqual((session["phase"], session["classification"]), ("idle", "DONE"))
            session = self.apply("Notification", start,
                                 {"notification_type": "quota_auto_resume_stale"})
            self.assertEqual((session["phase"], session["classification"]),
                             ("waiting-quota", "WAITING-ON-QUOTA"))
            session = self.apply("Stop", start)
            self.assertEqual((session["phase"], session["classification"]), ("idle", "DONE"))
            session = self.apply("StopFailure", start,
                                 {"error": "rate_limit 429 resets at 10am"})
            self.assertEqual((session["phase"], session["classification"]),
                             ("waiting-quota", "WAITING-ON-QUOTA"))
            session = self.apply("StopFailure", start, {"error": "server error"})
            self.assertEqual((session["phase"], session["classification"]), ("idle", "ERROR"))
            session = self.apply("SessionEnd", start)
            self.assertEqual((session["phase"], session["classification"]),
                             ("ended", start[1]))

    def test_subagent_stop_repairs_only_stopped_mid_task_idle(self):
        session = self.apply("SubagentStop", ("idle", "STOPPED-MID-TASK"), {"agent_id": "a1"})
        self.assertEqual((session["phase"], session["classification"]), ("idle", "DONE"))
        for start in self.START_STATES:
            if start == ("idle", "STOPPED-MID-TASK"):
                continue
            session = self.apply("SubagentStop", start, {"agent_id": "a1"})
            self.assertEqual((session["phase"], session["classification"]), start)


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

    def test_idle_compact_state_is_repaired_on_load(self):
        (self.state / "sessions").mkdir(parents=True)
        broken = {"schema_version": 1, "session_id": "old1", "phase": "working",
                  "classification": "DONE", "last_event": "PostCompact",
                  "last_event_at": BASE - 1000, "alerts": {"stall": {"since": BASE - 10}}}
        (self.state / "sessions" / "old1.json").write_text(json.dumps(broken))
        res = subprocess.run([sys.executable, str(SCRIPT), "status", "--json"],
                             text=True, capture_output=True, env=self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        row = json.loads(res.stdout)["sessions"][0]
        self.assertEqual(row["phase"], "idle")

    def test_late_subagent_stop_stopped_mid_task_state_is_repaired(self):
        (self.state / "sessions").mkdir(parents=True)
        broken = {"schema_version": 1, "session_id": "old1", "phase": "working",
                  "classification": "STOPPED-MID-TASK", "last_event": "SubagentStop",
                  "last_event_at": BASE - 1000, "failure_streak": 0, "subagents": {}}
        (self.state / "sessions" / "old1.json").write_text(json.dumps(broken))
        res = subprocess.run([sys.executable, str(SCRIPT), "status", "--json"],
                             text=True, capture_output=True, env=self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        row = json.loads(res.stdout)["sessions"][0]
        self.assertEqual(row["phase"], "idle")
        self.assertEqual(row["classification"], "DONE")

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
