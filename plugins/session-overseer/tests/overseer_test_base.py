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
        for key in ("LC_TERMINAL", "TERM_PROGRAM"):
            self.env.pop(key, None)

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
