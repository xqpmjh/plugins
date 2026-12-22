#!/usr/bin/env bash
# --- worktrees ----------------------------------------------------------------
# Claude Code files a session's prompts under its launch directory even after
# EnterWorktree relocates it; the status line's workspace paths then point at
# the worktree. The session's newest history entry names the real project.
WT_MAIN="$WORK/wt-main"
WT_LAUNCH="$WT_MAIN/skills/workflow/bye"
WT_LINK="$WT_MAIN/.claude/worktrees/feature"
WT_LINK2="$WT_MAIN/.claude/worktrees/empty"
mkdir -p "$WT_LAUNCH"
git init -q "$WT_MAIN"
git -C "$WT_MAIN" symbolic-ref HEAD refs/heads/main
git -C "$WT_MAIN" -c user.name=test -c user.email=test@example.com commit -q --allow-empty -m init
git -C "$WT_MAIN" worktree add -q -b feature "$WT_LINK"
git -C "$WT_MAIN" worktree add -q -b empty "$WT_LINK2"
python3 - "$CONFIG/history.jsonl" "$WT_MAIN" "$WT_LAUNCH" "$WT_LINK" <<'PY'
import json
import sys
import time

path, main, launch, link = sys.argv[1:5]
now = int(time.time() * 1000)
rows = [
    (main, "repo root prompt", "wt-root-0001"),
    (link, "worktree local prompt", "wt-local-0001"),
    (launch, "worktree launch prompt A", "wt-session-0001"),
    (launch, "other session prompt", "other-session-0001"),
    (launch, "worktree launch prompt B", "wt-session-0001"),
]
with open(path, "a", encoding="utf-8") as fh:
    for i, (project, display, sid) in enumerate(rows):
        fh.write(json.dumps({
            "display": display, "project": project, "sessionId": sid,
            "timestamp": now - (len(rows) - 1 - i) * 60000, "pastedContents": {},
        }, ensure_ascii=False) + "\n")
PY

wt_sample() {
  python3 - "$1" "${2:-}" <<'PY'
import json
import sys
payload = {"model": {"display_name": "Claude"},
           "workspace": {"current_dir": sys.argv[1], "project_dir": sys.argv[1]}}
if sys.argv[2]:
    payload["session_id"] = sys.argv[2]
print(json.dumps(payload))
PY
}

WT_SAMPLE="$(wt_sample "$WT_LINK" wt-session-0001)"
WT_OUT="$(printf '%s' "$WT_SAMPLE" | CLAUDE_HISTORY_SCOPE=session CLAUDE_HISTORY_WIDTH=140 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "a worktree session finds prompts recorded under its launch dir" 'printf "%s" "$WT_OUT" | grep -q "worktree launch prompt B"'
check "a session-scoped worktree bar keeps only its own session" '! printf "%s" "$WT_OUT" | grep -q "other session prompt"'
check "the worktree left path follows current_dir" 'printf "%s" "$WT_OUT" | grep -qF "$WT_LINK"'

WT_UNSCOPED="$(printf '%s' "$WT_SAMPLE" | CLAUDE_HISTORY_WIDTH=140 python3 "$SCRIPTS/statusline.py" | sed 's/\x1b\[[0-9;]*m//g')"
check "without session scope the worktree still anchors to the launch project" 'printf "%s" "$WT_UNSCOPED" | grep -q "worktree launch prompt B" && printf "%s" "$WT_UNSCOPED" | grep -q "other session prompt"'
check "launch-project entries win over the worktree path and repo root" '! printf "%s" "$WT_UNSCOPED" | grep -q "worktree local prompt\|repo root prompt"'

# No session id: a worktree with no entries of its own falls back to the main
# work tree root, the project key of a session launched at the repo root.
WT2_JSON="$(python3 "$SCRIPTS/history_bar.py" --full "$WT_LINK2" 10)"
check "a worktree without history falls back to the main worktree root" 'printf "%s" "$WT2_JSON" | grep -q "repo root prompt"'
check "the main-worktree fallback does not pull the launch subdir prompts" '! printf "%s" "$WT2_JSON" | grep -q "worktree launch prompt\|worktree local prompt"'
WT2_SAMPLE="$(wt_sample "$WT_LINK2")"
WT2_BAR="$(printf '%s' "$WT2_SAMPLE" | CLAUDE_HISTORY_WIDTH=140 python3 "$SCRIPTS/statusline.py")"
check "the status line also falls back to the main worktree root" 'printf "%s" "$WT2_BAR" | grep -q "repo root prompt"'

WT_FULL="$(python3 "$SCRIPTS/history_bar.py" --full "$WT_LINK" 50 --origin wt-session-0001)"
check "--full --origin lists entries from the session's launch project" 'printf "%s" "$WT_FULL" | grep -q "worktree launch prompt B" && printf "%s" "$WT_FULL" | grep -q "other session prompt"'
check "--full --origin does not list the worktree path or repo root" '! printf "%s" "$WT_FULL" | grep -q "worktree local prompt\|repo root prompt"'

# A gitdir file without commondir (the shape of a submodule) is not a linked
# worktree and must not offer the superproject root as a candidate.
WT_FAKE_SUB="$WT_MAIN/vendor/sub"
mkdir -p "$WT_FAKE_SUB" "$WT_MAIN/.git/modules/vendor-sub"
printf 'gitdir: %s\n' "$WT_MAIN/.git/modules/vendor-sub" > "$WT_FAKE_SUB/.git"
WT_SUB_OUT="$(wt_sample "$WT_FAKE_SUB" | CLAUDE_HISTORY_WIDTH=140 python3 "$SCRIPTS/statusline.py")"
check "a submodule-like gitdir does not map to the superproject" '! printf "%s" "$WT_SUB_OUT" | grep -q "repo root prompt"'
