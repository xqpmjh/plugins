#!/usr/bin/env bash
# --- install / uninstall ------------------------------------------------------
cat > "$CONFIG/settings.json" <<'JSON'
{
  "model": "sonnet",
  "permissions": {
    "allow": ["Bash(ls:*)"]
  }
}
JSON
BEFORE="$(shasum "$CONFIG/settings.json" | awk '{print $1}')"
bash "$SCRIPTS/install.sh" --dry-run --lang zh >/dev/null
check "dry-run does not change settings" '[ "$(shasum "$CONFIG/settings.json" | awk "{print \$1}")" = "$BEFORE" ]'

check "--session adds the scope flag" 'bash "$SCRIPTS/install.sh" --dry-run --session | grep -q "CLAUDE_HISTORY_SCOPE=session"'
bash "$SCRIPTS/install.sh" --lang zh --paste >/dev/null
check "install sets statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
c=d[\"statusLine\"][\"command\"]
assert \"CLAUDE_HISTORY_LANG=zh\" in c and \"CLAUDE_HISTORY_PASTE=1\" in c
assert \"prompt-history-bar/statusline.py\" in c
" "$CONFIG/settings.json"'
check "install keeps other settings" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d[\"model\"]==\"sonnet\"
assert d[\"permissions\"][\"allow\"]==[\"Bash(ls:*)\"]
" "$CONFIG/settings.json"'
check "install creates a backup" 'ls "$CONFIG"/settings.json.bak.* >/dev/null 2>&1'
check "install copies the runtime" '[ -f "$CONFIG/statusline/prompt-history-bar/statusline.py" ] && [ -f "$CONFIG/statusline/prompt-history-bar/entries.py" ] && [ -f "$CONFIG/statusline/prompt-history-bar/transcript.py" ] && [ -f "$CONFIG/statusline/prompt-history-bar/peers.py" ]'
INSTALLED_OUT="$(printf '%s' "$SAMPLE" | CLAUDE_HISTORY_WIDTH=100 python3 "$CONFIG/statusline/prompt-history-bar/statusline.py")"
check "installed runtime renders history" 'printf "%s" "$INSTALLED_OUT" | grep -q "newest prompt"'

AFTER="$(shasum "$CONFIG/settings.json" | awk '{print $1}')"
bash "$SCRIPTS/install.sh" --lang zh --paste >/dev/null
check "reinstall is a no-op" '[ "$(shasum "$CONFIG/settings.json" | awk "{print \$1}")" = "$AFTER" ]'

# --refresh writes refreshInterval next to the command.
check "--refresh shows in dry-run" 'bash "$SCRIPTS/install.sh" --dry-run --lang zh --paste --refresh 10 | grep -q "refreshInterval: 10"'
check "--refresh rejects non-numbers" '! bash "$SCRIPTS/install.sh" --dry-run --refresh abc >/dev/null 2>&1'
check "--refresh rejects 0" '! bash "$SCRIPTS/install.sh" --dry-run --refresh 0 >/dev/null 2>&1'
bash "$SCRIPTS/install.sh" --lang zh --paste --refresh 10 >/dev/null
check "--refresh sets refreshInterval without --force" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d[\"statusLine\"][\"refreshInterval\"]==10
assert \"CLAUDE_HISTORY_LANG=zh\" in d[\"statusLine\"][\"command\"]
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'
AFTER_R="$(shasum "$CONFIG/settings.json" | awk '{print $1}')"
bash "$SCRIPTS/install.sh" --lang zh --paste --refresh 10 >/dev/null
check "reinstall with --refresh is a no-op" '[ "$(shasum "$CONFIG/settings.json" | awk "{print \$1}")" = "$AFTER_R" ]'
bash "$SCRIPTS/install.sh" --lang zh --paste >/dev/null
check "dropping --refresh removes refreshInterval" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"refreshInterval\" not in d[\"statusLine\"]
" "$CONFIG/settings.json"'

# Replacing an existing statusLine (the local migration path).
python3 - "$CONFIG/settings.json" <<'PY'
import json
import sys
p = sys.argv[1]
d = json.load(open(p))
d["statusLine"] = {"type": "command", "command": "bash /old/statusline.sh"}
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False)
PY
bash "$SCRIPTS/install.sh" --lang zh --paste --force >/dev/null
check "force replaces an existing statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"prompt-history-bar/statusline.py\" in d[\"statusLine\"][\"command\"]
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'
if [ "$(grep -c '"statusLine"' "$CONFIG/settings.json")" = "1" ]; then
  ok "force keeps exactly one statusLine key"
else
  no "force keeps exactly one statusLine key"
fi

bash "$CONFIG/statusline/prompt-history-bar/uninstall.sh" --purge >/dev/null
check "uninstall removes statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"statusLine\" not in d
assert d[\"model\"]==\"sonnet\"
assert d[\"permissions\"][\"allow\"]==[\"Bash(ls:*)\"]
" "$CONFIG/settings.json"'
check "uninstall --purge removes the runtime copy" '[ ! -e "$CONFIG/statusline/prompt-history-bar" ]'

# --- installer without the shell wrappers -------------------------------------
# Some distribution channels (ModelScope's npx install among them) drop *.sh
# files, so install.py has to work on its own.
NOSH="$WORK/nosh/scripts"
mkdir -p "$NOSH"
cp "$SCRIPTS"/*.py "$NOSH/"
printf '{"model": "sonnet"}\n' > "$CONFIG/settings.json"
CLAUDE_CONFIG_DIR="$CONFIG" python3 "$NOSH/install.py" --lang zh --paste >/dev/null
check "install.py works without the shell wrappers" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
c=d[\"statusLine\"][\"command\"]
assert \"CLAUDE_HISTORY_LANG=zh\" in c and \"CLAUDE_HISTORY_PASTE=1\" in c
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'
check "install.py copies the runtime" '[ -f "$CONFIG/statusline/prompt-history-bar/install.py" ]'
check "install.py rejects --refresh 0" '! python3 "$NOSH/install.py" --dry-run --refresh 0 >/dev/null 2>&1'
CLAUDE_CONFIG_DIR="$CONFIG" python3 "$CONFIG/statusline/prompt-history-bar/install.py" --uninstall --purge >/dev/null
check "install.py --uninstall --purge from the runtime copy" '[ ! -e "$CONFIG/statusline/prompt-history-bar" ]'
check "install.py --uninstall removes statusLine" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"statusLine\" not in d
assert d[\"model\"]==\"sonnet\"
" "$CONFIG/settings.json"'

# A settings directory the installer cannot write (a sandbox, for example):
# exit 5 with a readable message instead of a traceback.
RO="$WORK/readonly"
mkdir -p "$RO"
printf '{"model": "sonnet", "statusLine": {"type": "command", "command": "/x/prompt-history-bar/statusline.py"}}\n' > "$RO/settings.json"
chmod 500 "$RO"
set +e
RO_ERR="$(CLAUDE_CONFIG_DIR="$RO" python3 "$SCRIPTS/install.py" --uninstall 2>&1)"
RO_CODE=$?
set -e
chmod 700 "$RO"
check "a denied settings write exits 5" '[ "$RO_CODE" = 5 ]'
check "a denied settings write prints no traceback" '! printf "%s" "$RO_ERR" | grep -q Traceback'
check "a denied settings write says settings were not modified" 'printf "%s" "$RO_ERR" | grep -q "not modified"'
check "a denied settings write leaves the file alone" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"statusLine\" in d
" "$RO/settings.json"'

# A fresh config dir with no settings.json, an empty settings file, a duplicate
# top-level statusLine, and non-ASCII digits in --refresh.
FRESH_NONE="$WORK/fresh-none"
mkdir -p "$FRESH_NONE"
CLAUDE_CONFIG_DIR="$FRESH_NONE" python3 "$NOSH/install.py" --lang en >/dev/null
check "install into a missing settings.json creates it" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert \"prompt-history-bar/statusline.py\" in d[\"statusLine\"][\"command\"]
" "$FRESH_NONE/settings.json"'

FRESH_EMPTY="$WORK/fresh-empty"
mkdir -p "$FRESH_EMPTY"
printf '' > "$FRESH_EMPTY/settings.json"
set +e
python3 "$SCRIPTS/settings_helper.py" --settings "$FRESH_EMPTY/settings.json" --command "python3 /x/statusline.py" >/dev/null 2>&1
EMPTY_CODE=$?
set -e
check "an empty settings.json gets a statusLine" '[ "$EMPTY_CODE" = 0 ] && python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d[\"statusLine\"][\"command\"]==\"python3 /x/statusline.py\"
" "$FRESH_EMPTY/settings.json"'

DUP="$WORK/dup"
mkdir -p "$DUP"
cat > "$DUP/settings.json" <<'JSON'
{
  "model": "sonnet",
  "statusLine": {"type": "command", "command": "/one/statusline.py"},
  "statusLine": {"type": "command", "command": "/two/statusline.py"}
}
JSON
DUP_BEFORE="$(shasum "$DUP/settings.json" | awk '{print $1}')"
set +e
DUP_OUT="$(python3 "$SCRIPTS/settings_helper.py" --settings "$DUP/settings.json" --command "python3 /x/statusline.py" 2>&1)"
DUP_CODE=$?
set -e
check "duplicate top-level statusLine is refused" '[ "$DUP_CODE" = 4 ]'
check "duplicate message names the key" 'printf "%s" "$DUP_OUT" | grep -q "duplicate top-level key.*statusLine"'
check "duplicate refusal prints no traceback" '! printf "%s" "$DUP_OUT" | grep -q Traceback'
check "duplicate refusal leaves settings unchanged" '[ "$(shasum "$DUP/settings.json" | awk "{print \$1}")" = "$DUP_BEFORE" ]'

for val in '²' '٥' '1e2' 'abc' '0'; do
  set +e
  python3 "$NOSH/install.py" --dry-run --refresh "$val" >/dev/null 2>&1
  c1=$?
  python3 "$SCRIPTS/settings_helper.py" --settings "$DUP/settings.json" --command x --refresh "$val" >/dev/null 2>&1
  c2=$?
  set -e
  check "--refresh rejects $val (install.py)" '[ "$c1" = 2 ]'
  check "--refresh rejects $val (settings_helper)" '[ "$c2" = 2 ]'
done
set +e
BAD_REFRESH_OUT="$(python3 "$NOSH/install.py" --dry-run --refresh '²' 2>&1)"
set -e
check "a unicode-digit --refresh prints no traceback" '! printf "%s" "$BAD_REFRESH_OUT" | grep -q Traceback'
