#!/usr/bin/env bash
# Choice-box (AskUserQuestion) answers are not in history.jsonl; they come from
# the session transcript, merged by time and marked with "↳".
CH="$WORK/choices"
CSID="choice-session-0001"
mkdir -p "$CH" "$CONFIG/projects/choice"
python3 - "$CONFIG" "$CH" "$CSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def result(ms, answers, **extra):
    rec = {"type": "user", "sessionId": sid, "timestamp": iso(ms),
           "message": {"content": [{"type": "tool_result"}]},
           "toolUseResult": {"questions": [], "answers": answers}}
    rec.update(extra)
    return rec


with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, text in ((now - 5000, "before the question"), (now - 1000, "after the answer")):
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": {}}) + "\n")
with open(config + "/projects/choice/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps(result(now - 9000, {"q0": "too old answer"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(result(now - 3000, {"应用全部？": "全部应用（推荐）", "Should we also rewrite the whole module?": "先不改"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps({"type": "user", "sessionId": sid, "timestamp": iso(now - 2500),
                         "message": {"content": [{"type": "tool_result", "is_error": True}]},
                         "toolUseResult": "Error: rejected"}) + "\n")
    fh.write(json.dumps(result(now - 2000, {"q3": "sidechain answer"}, isSidechain=True)) + "\n")
PY
CH_ON="$(python3 "$SCRIPTS/history_bar.py" "$CH" 2)"
CH_ALL="$(python3 "$SCRIPTS/history_bar.py" "$CH" 10)"
CH_OFF="$(CLAUDE_HISTORY_CHOICES=0 python3 "$SCRIPTS/history_bar.py" "$CH" 10)"
check "a choice-box shows question → answer, joined across questions, without the recommended tag" 'printf "%s" "$CH_ALL" | grep -q "↳ 应用全部 → 全部应用 / "'
check "a long question is cut so the answer stays" 'printf "%s" "$CH_ALL" | grep -q "Should we also … → 先不改"'
check "choice answers sit between prompts by time" 'printf "%s" "$CH_ALL" | grep -q "after the answer.*↳ .* → 全部应用.*before the question"'
check "a rejected question and a sidechain answer are not shown" '! printf "%s" "$CH_ALL" | grep -q "sidechain answer\|rejected"'
check "choice answers count toward the entry limit" '! printf "%s" "$CH_ON" | grep -q "before the question" && printf "%s" "$CH_ON" | grep -q "→ 全部应用"'
check "CLAUDE_HISTORY_CHOICES=0 hides choice answers" '! printf "%s" "$CH_OFF" | grep -q "↳"'

# Cross-session messages from another Claude Code session (kind "peer",
# <cross-session-message>) are absent from history.jsonl; they come from the
# session transcript, merged by time and marked "⇄". Subagent hand-backs
# (<agent-message>) are not shown.
PR="$WORK/peers"
PSID="peer-session-0001"
mkdir -p "$PR" "$CONFIG/projects/peer"
python3 - "$CONFIG" "$PR" "$PSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def user(ms, content, **extra):
    rec = {"type": "user", "sessionId": sid, "timestamp": iso(ms),
           "isMeta": True, "promptSource": "system",
           "message": {"content": content}}
    rec.update(extra)
    return rec


with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, text in ((now - 5000, "before the peer message"), (now - 1000, "after the peer message")):
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": {}}) + "\n")
with open(config + "/projects/peer/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps(user(
        now - 3000,
        'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/x.sock" from-name="other-tab" from-mode="prompting">\ntag body\n</cross-session-message>',
        origin={"kind": "peer", "name": "other-tab", "fromMode": "prompting",
                "body": "Relay the user request\nsecond line"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 4000,
        'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/y.sock" from-name="tag-only">\nfallback body line\n</cross-session-message>'),
        ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 2500,
        'Another Claude session sent a message:\n<agent-message from="agent-1">\nsubagent report line\n</agent-message>',
        origin={"kind": "peer", "name": "general-purpose",
                "body": "subagent report line"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 2200,
        'Another Claude session sent a message:\n<agent-message from="agent-2">\nagent prompting line\n</agent-message>',
        origin={"kind": "peer", "name": "agent-x", "fromMode": "prompting",
                "body": "agent prompting line"}), ensure_ascii=False) + "\n")
    fh.write(json.dumps(user(
        now - 1800,
        'please explain <cross-session-message from-name="fake">typed tag line</cross-session-message>',
        promptSource="typed",
        origin={"kind": "human"}), ensure_ascii=False) + "\n")
PY
PR_ON="$(python3 "$SCRIPTS/history_bar.py" "$PR" 10)"
PR_OFF="$(CLAUDE_HISTORY_PEERS=0 python3 "$SCRIPTS/history_bar.py" "$PR" 10)"
PR_ONLY="$(python3 "$SCRIPTS/history_bar.py" "$PR" 2)"
check "a cross-session message shows sender and first body line, marked ⇄" 'printf "%s" "$PR_ON" | grep -q "⇄ @other-tab: Relay the user request" && ! printf "%s" "$PR_ON" | grep -q "second line"'
check "a cross-session message falls back to the <cross-session-message> block" 'printf "%s" "$PR_ON" | grep -q "⇄ @tag-only: fallback body line"'
check "a subagent hand-back is not shown" '! printf "%s" "$PR_ON" | grep -q "subagent report line\|agent prompting line"'
check "a typed prompt quoting the message tag is not shown as a peer message" '! printf "%s" "$PR_ON" | grep -q "⇄ @fake"'
check "cross-session messages sit between prompts by time" 'printf "%s" "$PR_ON" | grep -q "after the peer message.*⇄ @other-tab.*before the peer message"'
check "cross-session messages count toward the entry limit" 'printf "%s" "$PR_ONLY" | grep -q "⇄ @other-tab" && ! printf "%s" "$PR_ONLY" | grep -q "fallback body line" && ! printf "%s" "$PR_ONLY" | grep -q "before the peer message"'
check "CLAUDE_HISTORY_PEERS=0 hides cross-session messages" '! printf "%s" "$PR_OFF" | grep -q "⇄"'
PR_FULL="$(python3 "$SCRIPTS/history_bar.py" --full "$PR" 20 --session "$PSID")"
check "--full lists cross-session messages in the session group" 'printf "%s" "$PR_FULL" | grep -q "⇄ @other-tab"'

# A session that has not typed any prompt yet still shows the message another
# session sent to it, with session scope.
FP="$WORK/peers-fresh"
FSID="fresh-session-0001"
mkdir -p "$FP" "$CONFIG/projects/fresh"
python3 - "$CONFIG" "$FSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, sid = sys.argv[1:3]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


with open(config + "/projects/fresh/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps({
        "type": "user", "sessionId": sid, "timestamp": iso(now - 1000),
        "isMeta": True, "promptSource": "system",
        "message": {"content": 'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/z.sock" from-name="other-tab" from-mode="prompting">\nhello from the other tab\n</cross-session-message>'},
        "origin": {"kind": "peer", "name": "other-tab", "fromMode": "prompting",
                   "body": "hello from the other tab"}}, ensure_ascii=False) + "\n")
PY
FRESH_SAMPLE="$(python3 -c 'import json,sys; print(json.dumps({"model":{"display_name":"Claude"},"workspace":{"current_dir":sys.argv[1]},"session_id":sys.argv[2]}))' "$FP" "$FSID")"
FRESH_OUT="$(printf '%s' "$FRESH_SAMPLE" | CLAUDE_HISTORY_SCOPE=session CLAUDE_HISTORY_WIDTH=140 python3 "$SCRIPTS/statusline.py")"
check "a session with no typed prompts still shows its cross-session message" 'printf "%s" "$FRESH_OUT" | grep -q "⇄ @other-tab: hello from the other tab"'

# A cross-session message early in a long transcript stays visible past the
# 4 MiB window used for choices and cancels.
PB="$WORK/peers-big"
BSID="big-session-0001"
mkdir -p "$PB" "$CONFIG/projects/big"
python3 - "$CONFIG" "$PB" "$BSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    fh.write(json.dumps({"display": "after the big transcript", "project": proj, "sessionId": sid,
                         "timestamp": now - 1000, "pastedContents": {}}) + "\n")
with open(config + "/projects/big/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    fh.write(json.dumps({
        "type": "user", "sessionId": sid, "timestamp": iso(now - 600000),
        "isMeta": True, "promptSource": "system",
        "message": {"content": 'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/b.sock" from-name="old-tab" from-mode="prompting">\nearly message\n</cross-session-message>'},
        "origin": {"kind": "peer", "name": "old-tab", "fromMode": "prompting",
                   "body": "early message"}}, ensure_ascii=False) + "\n")
    filler = "x" * 9000
    for _ in range(500):
        fh.write(json.dumps({"type": "assistant", "sessionId": sid, "timestamp": iso(now - 500000),
                             "message": {"content": [{"type": "text", "text": filler}]}}) + "\n")
PY
PB_OUT="$(python3 "$SCRIPTS/history_bar.py" "$PB" 10)"
check "a cross-session message early in a >4 MiB transcript is still found" 'printf "%s" "$PB_OUT" | grep -q "⇄ @old-tab: early message"'

python3 - "$CONFIG" "$BSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, sid = sys.argv[1:3]
ms = int(time.time() * 1000) - 400000
stamp = datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")
with open(config + "/projects/big/" + sid + ".jsonl", "a", encoding="utf-8") as fh:
    fh.write(json.dumps({
        "type": "user", "sessionId": sid, "timestamp": stamp,
        "isMeta": True, "promptSource": "system",
        "message": {"content": 'Another Claude session sent a message:\n<cross-session-message from="uds:/tmp/c.sock" from-name="new-tab" from-mode="prompting">\nlate message\n</cross-session-message>'},
        "origin": {"kind": "peer", "name": "new-tab", "fromMode": "prompting",
                   "body": "late message"}}, ensure_ascii=False) + "\n")
PY
PB_APPEND="$(python3 "$SCRIPTS/history_bar.py" "$PB" 10)"
check "a message appended after a cached scan is found" 'printf "%s" "$PB_APPEND" | grep -q "⇄ @new-tab: late message"'

# A prompt cancelled with Esc before the agent wrote text or called a tool is
# dropped; an interrupt after any agent work, or a rejected tool call, is not.
CX="$WORK/cancelled"
XSID="cancel-session-0001"
mkdir -p "$CX" "$CONFIG/projects/cancel"
python3 - "$CONFIG" "$CX" "$XSID" <<'PY'
import json
import sys
import time
from datetime import datetime, timezone

config, proj, sid = sys.argv[1:4]
now = int(time.time() * 1000)


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def user(ms, text, **extra):
    rec = {"type": "user", "sessionId": sid, "timestamp": iso(ms),
           "message": {"content": [{"type": "text", "text": text}]}}
    rec.update(extra)
    return rec


def agent(ms, block):
    return {"type": "assistant", "sessionId": sid, "timestamp": iso(ms),
            "message": {"content": [block]}}


prompts = [(now - 80000, "cancelled at once"), (now - 60000, "cancelled after tool"),
           (now - 40000, "tool rejected"), (now - 20000, "answered normally")]
with open(config + "/history.jsonl", "a", encoding="utf-8") as fh:
    for ts, text in prompts:
        fh.write(json.dumps({"display": text, "project": proj, "sessionId": sid,
                             "timestamp": ts, "pastedContents": {}}) + "\n")
recs = []
for ts, text in prompts:
    recs.append(user(ts + 300, text, promptSource="typed"))
    if text == "cancelled at once":
        recs.append(agent(ts + 900, {"type": "thinking", "thinking": "..."}))
        recs.append(user(ts + 2000, "[Request interrupted by user]"))
    elif text == "cancelled after tool":
        recs.append(agent(ts + 900, {"type": "tool_use", "id": "t1", "name": "Bash", "input": {}}))
        recs.append(user(ts + 2000, "[Request interrupted by user]"))
    elif text == "tool rejected":
        recs.append(agent(ts + 900, {"type": "text", "text": "running it"}))
        recs.append(user(ts + 2000, "[Request interrupted by user for tool use]"))
    else:
        recs.append(agent(ts + 900, {"type": "text", "text": "done"}))
with open(config + "/projects/cancel/" + sid + ".jsonl", "w", encoding="utf-8") as fh:
    for rec in recs:
        fh.write(json.dumps(rec) + "\n")
PY
CX_ON="$(python3 "$SCRIPTS/history_bar.py" "$CX" 10)"
CX_OFF="$(CLAUDE_HISTORY_CANCELLED=0 python3 "$SCRIPTS/history_bar.py" "$CX" 10)"
check "a prompt cancelled before any agent work is dropped" '! printf "%s" "$CX_ON" | grep -q "cancelled at once"'
check "a prompt interrupted after a tool call stays" 'printf "%s" "$CX_ON" | grep -q "cancelled after tool"'
check "a rejected tool call does not drop its prompt" 'printf "%s" "$CX_ON" | grep -q "tool rejected"'
check "an answered prompt stays" 'printf "%s" "$CX_ON" | grep -q "answered normally"'
check "CLAUDE_HISTORY_CANCELLED=0 keeps cancelled prompts" 'printf "%s" "$CX_OFF" | grep -q "cancelled at once"'
