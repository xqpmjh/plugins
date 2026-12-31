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
        self.assertIn("no activity for", res.stdout)
        self.assertIn("continue and report progress and blockers", res.stdout)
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
    def probe_model(self, model, window, pct):
        payload = {"session_id": "s1",
                   "model": {"id": model, "display_name": model},
                   "context_window": {"used_percentage": pct,
                                      "context_window_size": window}}
        res = self.run_cli(["statusline"], payload)
        self.assertEqual(res.returncode, 0, res.stderr)
        return res.stdout

    def test_context_cliff_and_postcompact_clears(self):
        self.start()
        self.probe(pct=86)
        self.advance(200)
        out = self.probe(pct=87)
        self.assertEqual(self.alert_kinds(), [])
        self.advance(101)
        out = self.probe(pct=92)
        self.assertIn("context cliff", out)
        self.assertEqual(self.alert_kinds(), ["context-cliff"])
        self.hook("PostCompact")
        self.probe(pct=40)
        self.assertEqual(self.alert_kinds(), [])
        self.assertNotIn("context cliff", self.probe(pct=40))

    def test_context_critical_fires_at_critical_threshold(self):
        self.set_config(notify="true")
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        out = self.probe(pct=96)
        self.assertIn("context critical", out)
        self.assertEqual(self.alert_kinds(), ["context-critical"])
        self.assertEqual(self.status()["proposal"]["kind"], "context-critical")
        self.assertIn("context-critical", [n["kind"] for n in self.notifications()])

    def test_context_critical_fires_after_two_pressure_probes(self):
        self.set_config(notify="true")
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.assertNotIn("context critical", self.probe(pct=91))
        self.assertEqual(self.alert_kinds(), [])
        self.assertIn("context critical", self.probe(pct=91))
        self.assertEqual(self.alert_kinds(), ["context-critical"])
        self.probe(pct=40)
        self.assertEqual(self.alert_kinds(), [])

    def test_model_switch_is_recorded_and_fast_detection_recovers(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.probe_model("model-a", 200000, 91)
        row = self.status()
        self.assertEqual(row["model_id"], "model-a")
        self.assertEqual(row["context_window_size"], 200000)
        self.assertEqual(self.alert_kinds(), [])
        self.advance(10)
        self.probe_model("model-b", 1000000, 40)
        self.assertEqual(self.alert_kinds(), [])
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(len(state["model_events"]), 1)
        event = state["model_events"][0]
        self.assertEqual((event["from"], event["to"]), ("model-a", "model-b"))
        self.assertEqual((event["from_window"], event["to_window"]), (200000, 1000000))
        self.assertEqual(state["context_high_streak"], 0)
        self.assertIsNone(state.get("high_context_since"))
        self.advance(10)
        self.probe_model("model-a", 200000, 91)
        self.assertEqual(self.alert_kinds(), [])
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(len(state["model_events"]), 2)
        self.assertEqual(state["context_high_streak"], 1)
        self.assertIsNotNone(state["high_context_since"])
        self.advance(10)
        self.assertIn("context critical", self.probe_model("model-a", 200000, 92))
        self.assertEqual(self.alert_kinds(), ["context-critical"])

    def test_precompact_compacting_alert_and_postcompact_clear(self):
        self.set_config(notify="true")
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.assertIn("context critical", self.probe(pct=97))
        out = self.hook("PreCompact", trigger="auto")
        self.assertEqual(self.alert_kinds(), ["compacting"])
        self.assertIn("compacting", out["systemMessage"])
        self.assertEqual(self.status()["proposal"]["kind"], "compacting")
        self.assertIn("compacting", self.probe(pct=97))
        self.advance(601)
        self.run_cli(["check"])
        self.assertIn("compact-hang", self.alert_kinds())
        self.assertNotIn("context-critical", self.alert_kinds())
        self.hook("PostCompact", trigger="auto")
        self.assertEqual(self.alert_kinds(), [])
        self.assertIsNone(self.status().get("proposal"))
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(state["context_high_streak"], 0)
        self.assertEqual(state["context_pct_at"], 0)
        self.assertNotIn("compacting", self.probe(pct=40))

    def test_model_change_without_context_sample_does_not_reuse_stale_pct(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.assertIn("context critical", self.probe_model("model-a", 200000, 97))
        res = self.run_cli(["statusline"], {"session_id": "s1",
                                           "model": {"id": "model-b"}})
        self.assertEqual(res.returncode, 0, res.stderr)
        state = json.loads((self.state / "sessions" / "s1.json").read_text())
        self.assertEqual(state["model_id"], "model-b")
        self.assertEqual(state["context_pct_at"], 0)
        self.assertEqual(self.alert_kinds(), [])

    def test_manual_compact_at_low_context_has_no_compacting_alert(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.probe(pct=40)
        out = self.hook("PreCompact", trigger="manual")
        self.assertEqual(self.alert_kinds(), [])
        self.assertNotIn("compacting", out.get("systemMessage", ""))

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

    def test_idle_compaction_keeps_phase_and_does_not_stall(self):
        self.start()
        self.hook("Stop")
        self.assertEqual(self.status()["phase"], "idle")
        self.hook("PreCompact", trigger="auto")
        self.assertEqual(self.status()["phase"], "idle")
        self.hook("PostCompact", trigger="auto")
        self.assertEqual(self.status()["phase"], "idle")
        self.advance(901)
        self.run_cli(["check"])
        self.assertEqual(self.alert_kinds(), [])

    def test_working_compaction_keeps_working(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.hook("PreCompact", trigger="auto")
        self.assertEqual(self.status()["phase"], "working")
        self.hook("PostCompact", trigger="auto")
        self.assertEqual(self.status()["phase"], "working")

    def test_resumed_activity_clears_classification_before_compact(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="work")
        self.hook("Stop")
        self.hook("PreToolUse", tool_name="Bash", tool_input={"command": "x"})
        row = self.status()
        self.assertEqual(row["phase"], "working")
        self.assertEqual(row["classification"], "")
        self.hook("PreCompact", trigger="auto")
        self.assertEqual(self.status()["phase"], "working")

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

    def test_late_subagent_stop_clears_stopped_mid_task(self):
        self.start()
        self.hook("UserPromptSubmit", prompt="delegate")
        self.hook("SubagentStart", agent_id="a1", agent_type="Explore")
        self.hook("Stop")
        row = self.status()
        self.assertEqual(row["phase"], "idle")
        self.assertEqual(row["classification"], "STOPPED-MID-TASK")
        self.hook("SubagentStop", agent_id="a1")
        row = self.status()
        self.assertEqual(row["phase"], "idle")
        self.assertEqual(row["classification"], "DONE")
        self.assertNotIn("STOPPED-MID-TASK", self.probe(pct=20))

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


if __name__ == "__main__":
    unittest.main()
