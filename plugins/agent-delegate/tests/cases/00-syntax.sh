#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 0. syntax --------------------------------------------------------------
syntax_ok=1
for f in "$RUN" "$PLUGIN/scripts/adapters/qoder.sh" "$PLUGIN/scripts/adapters/dsh.sh" "$PLUGIN/scripts/adapters/doubao.sh" "$PLUGIN/scripts/adapters/workbuddy.sh" "$PLUGIN/scripts/adapters/opencode.sh" "$PLUGIN/scripts/adapters/_template.sh"; do
  zsh -n "$f" || { bad "zsh -n failed: $f"; syntax_ok=0; }
done
(( syntax_ok )) && ok
python3 -I - "$PLUGIN/scripts/agent-state.py" "$PLUGIN/scripts/agent_state_running.py" "$PLUGIN/scripts/agent_state_credits.py" "$PLUGIN/scripts/agent_run_helper.py" <<'PY' && ok || bad "python syntax: python helpers"
import sys
for path in sys.argv[1:]:
    compile(open(path, encoding="utf-8").read(), path, "exec")
PY
if command -v node >/dev/null 2>&1; then
  for js in qwenwork-common.mjs qwenwork-models.mjs qwenwork-balance.mjs; do
    node --check "$PLUGIN/scripts/$js" && ok || bad "node --check failed: $js"
  done
fi

finish
