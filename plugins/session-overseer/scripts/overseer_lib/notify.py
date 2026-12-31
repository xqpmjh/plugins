"""Notification message text and backend selection.

Probe alerts call the desktop notifier; hook alerts also return a terminalSequence
(OSC 9 in iTerm2, replacing the desktop notification, or OSC 777 elsewhere).
Transport choices live here so a new terminal backend does not change evaluate
or hook wiring.
"""
from __future__ import annotations

import os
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


def terminal_backend(env: dict = None) -> str:
    """Pick the hook terminalSequence transport for the session's terminal."""
    env = os.environ if env is None else env
    lc_terminal = (env.get("LC_TERMINAL") or "").lower()
    term_program = (env.get("TERM_PROGRAM") or "").lower()
    if lc_terminal == "iterm2" or term_program in ("iterm.app", "iterm2"):
        return "osc9"
    return "osc777"


def terminal_sequence(kind: str, evidence: str, cfg: dict, env: dict = None) -> str:
    backend = terminal_backend(env)
    title = kind_label(kind, cfg.get("lang", "en"))
    body = _clean(evidence).replace(";", ",")
    if backend == "osc9":
        message = _clean("%s: %s: %s" % (PLUGIN_NAME, title, body))
        return "\x1b]9;%s\x07" % message
    if backend == "osc777":
        return "\x1b]777;notify;%s: %s;%s\x07" % (PLUGIN_NAME, title, body)
    return ""


def channel_uses_desktop(channel: str, env: dict = None) -> bool:
    """iTerm2 hook alerts use OSC 9 only; probe alerts keep the desktop backend."""
    return not (channel == "hook" and terminal_backend(env) == "osc9")
