#!/usr/bin/env bash
# --- syntax -------------------------------------------------------------------
check "python files compile" 'python3 -m py_compile "$SCRIPTS/statusline.py" "$SCRIPTS/history_bar.py" "$SCRIPTS/entries.py" "$SCRIPTS/transcript.py" "$SCRIPTS/peers.py" "$SCRIPTS/settings_helper.py" "$SCRIPTS/install.py"'
check "shell files parse" 'bash -n "$SCRIPTS/install.sh" && bash -n "$SCRIPTS/uninstall.sh" && bash -n "$ROOT/tests/run-tests.sh" && for f in "$ROOT"/tests/cases/*.sh; do bash -n "$f"; done'
