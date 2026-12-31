"""Notification message text and backend selection.

Both hook and probe alerts call the desktop notifier; only the hook path can
additionally return a terminalSequence. Transport choices live here so a new
terminal backend does not change evaluate or hook wiring.
"""
from __future__ import annotations

import shutil
import sys

from .constants import CONTROL_CHARS, KIND_LABEL, PLUGIN_NAME


def _clean(value) -> str:
    return CONTROL_CHARS.sub("", str(value))


def kind_label(kind: str, lang: str) -> str:
    labels = KIND_LABEL.get(lang, KIND_LABEL["en"])
    return labels.get(kind, kind)


def desktop_message(kind: str, evidence: str, proposal: str, lang: str) -> tuple:
    prefix = "监军" if lang == "zh" else "overseer"
    title = "%s: %s" % (prefix, kind_label(kind, lang))
    body = "%s — %s" % (_clean(evidence), _clean(proposal))
    return title, body


def desktop_backend(platform: str = None, notify_send: str = None) -> str:
    platform = sys.platform if platform is None else platform
    if platform == "darwin":
        return "osascript"
    if notify_send is None:
        notify_send = shutil.which("notify-send")
    return "notify-send" if notify_send else "none"


def terminal_backend() -> str:
    """Claude Code forwards OSC 777 through the hook reply's terminalSequence."""
    return "osc777"


def terminal_sequence(kind: str, evidence: str, cfg: dict) -> str:
    if terminal_backend() != "osc777":
        return ""
    title = kind_label(kind, cfg.get("lang", "en"))
    body = _clean(evidence).replace(";", ",")
    return "\x1b]777;notify;%s: %s;%s\x07" % (PLUGIN_NAME, title, body)
