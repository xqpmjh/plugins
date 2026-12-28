# shellcheck shell=bash
# shellcheck disable=SC2034  # read by the scripts that source this file
DATA=${CLAUDE_PLUGIN_DATA:-${HOME:-}/.claude/plugins/data/sensitive-info-guard}
DENYLIST=${SIG_DENYLIST:-$DATA/denylist.txt}
