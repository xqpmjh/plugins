#!/usr/bin/env python3
"""Cross-plugin contract for the statusline extra-row protocol.

The session-overseer wrapper reserves one row from prompt-history-bar through
CLAUDE_STATUSLINE_EXTRA_ROWS and merges its own line into that row. Both
plugins are self-contained, so this test is the place that runs the real pair.
"""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
OVERSEER = ROOT / "plugins" / "session-overseer" / "scripts" / "overseer.py"
HISTORY_STATUSLINE = (ROOT / "plugins" / "prompt-history-bar" / "skills" /
                      "prompt-history-bar" / "scripts" / "statusline.py")
ANSI = re.compile(r"\x1b\[[0-9;]*m")
NOW = "1800000000"


def display_width(text):
    return sum(2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1
               for ch in ANSI.sub("", text))


class StatuslineProtocol(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="statusline-protocol-"))
        self.config = self.tmp / "claude"
        self.state = self.tmp / "state"
        self.project = self.tmp / "project"
        self.config.mkdir()
        self.project.mkdir()
        if os.name == "nt":
            delegate = '"%s" "%s"' % (sys.executable, str(HISTORY_STATUSLINE))
        else:
            delegate = shlex.join([sys.executable, str(HISTORY_STATUSLINE)])
        meta = self.config / "session-overseer"
        meta.mkdir()
        (meta / "statusline.json").write_text(
            json.dumps({"delegate": delegate}), encoding="utf-8")
        self.env = dict(os.environ)
        for key in list(self.env):
            if key.startswith(("OVERSEER_", "CLAUDE_HISTORY_")) or key in (
                    "CLAUDE_STATUSLINE_EXTRA_ROWS", "COLUMNS", "LINES"):
                del self.env[key]
        self.env.update({
            "CLAUDE_CONFIG_DIR": str(self.config),
            "OVERSEER_STATE_DIR": str(self.state),
            "OVERSEER_TESTING": "1",
            "OVERSEER_NOW": NOW,
            "OVERSEER_NOTIFY_DISABLE": "1",
            "CLAUDE_HISTORY_WIDTH": "100",
        })
        self.payload = {
            "session_id": "s1",
            "model": {"display_name": "Claude"},
            "workspace": {"current_dir": str(self.project)},
            "context_window": {
                "total_input_tokens": 42000,
                "context_window_size": 200000,
                "used_percentage": 20,
            },
            "effort": {"level": "high"},
        }
        res = subprocess.run(
            [sys.executable, str(OVERSEER), "hook"],
            input=json.dumps({
                "hook_event_name": "SessionStart", "session_id": "s1",
                "source": "startup", "cwd": str(self.project),
            }),
            text=True, capture_output=True, env=self.env, cwd=str(self.tmp),
        )
        self.assertEqual(res.returncode, 0, res.stderr)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def statusline(self):
        res = subprocess.run(
            [sys.executable, str(OVERSEER), "statusline"],
            input=json.dumps(self.payload),
            text=True, capture_output=True, env=self.env, cwd=str(self.tmp),
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        return [ANSI.sub("", line) for line in res.stdout.splitlines()]

    def add_history(self, count=1):
        now = int(time.time() * 1000)
        with open(self.config / "history.jsonl", "a", encoding="utf-8") as fh:
            for i in range(count):
                entry = {
                    "project": str(self.project),
                    "display": "prompt %d" % (i + 1),
                    "timestamp": now - (count - 1 - i) * 60000,
                    "sessionId": "s1",
                }
                fh.write(json.dumps(entry) + "\n")

    def test_keeps_history_columns_aligned_on_the_reserved_row(self):
        self.add_history(4)
        rows = self.statusline()
        self.assertEqual(len(rows), 4, rows)
        self.assertTrue(rows[-1].startswith("overseer: idle"), rows[-1])
        self.assertIn("prompt 4", rows[-1])
        self.assertTrue(all("❯" in row for row in rows), rows)
        starts = {display_width(row.split("❯")[0]) for row in rows}
        self.assertEqual(len(starts), 1, rows)
        self.assertGreater(min(starts), 0)

    def test_uses_the_reserved_row_when_there_is_no_history(self):
        rows = self.statusline()
        self.assertEqual(len(rows), 4, rows)
        self.assertEqual(rows[-1].strip(), "overseer: idle", rows)


if __name__ == "__main__":
    unittest.main()
