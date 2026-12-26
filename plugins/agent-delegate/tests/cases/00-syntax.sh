#!/bin/zsh
source "${0:A:h:h}/harness.zsh"

# --- 0. syntax --------------------------------------------------------------
syntax_ok=1
for f in "$RUN" "$PLUGIN/scripts/adapters/qoder.sh" "$PLUGIN/scripts/adapters/dsh.sh" "$PLUGIN/scripts/adapters/doubao.sh" "$PLUGIN/scripts/adapters/_template.sh"; do
  zsh -n "$f" || { bad "zsh -n failed: $f"; syntax_ok=0; }
done
(( syntax_ok )) && ok

finish
