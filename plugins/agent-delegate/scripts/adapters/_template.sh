# Adapter contract for scripts/agent-run (sourced, not executed directly).
# Copy to scripts/adapters/<name>.sh, fill the values below, and run
# `agent-run --list-agents` + `tests/run.sh` (add a stub case for the new adapter).
#
# Globals agent-run reads after sourcing:
#   adapter_name                adapter selector passed with -a
#   adapter_default_model       default for -m (empty allowed)
#   adapter_default_effort      default for -r (empty allowed)
#   adapter_default_permission  default for -P
#   adapter_allowed_permissions zsh array of accepted -P values (default: accept_edits dont_ask)
#
# Functions:
#   adapter_run                 required. Called with AD_PROMPT, AD_MODEL, AD_EFFORT,
#                               AD_CWD, AD_PERM, AD_MAX_TURNS, AD_DRY_RUN,
#                               AD_RESUME_SESSION (empty, or a session id from -k).
#                               Prints ONE JSON object on stdout with keys:
#                                 is_error(bool), result(str|null), error(str|null),
#                                 error_code(int|str|null), subtype(str|null),
#                                 stop_reason(str|null), num_turns(int|null),
#                                 duration_ms(int|null), duration_api_ms(int|null),
#                                 credits(number|null), credits_scope("session"|"run"),
#                                 cost_usd(number|null),
#                                 usage_source("reported"|"unknown"), models([str]),
#                                 session_id(str|null)
#                               credits_scope="session" means credits is cumulative for
#                               the session (agent-run then derives credits_run as the delta).
#                               Exit status is the underlying CLI's exit status.
#   adapter_list_models         optional. Prints the current model list for --list-models.
# When AD_DRY_RUN is 1, adapter_run must not execute the CLI and should print
# {"dry_run": true, "agent": "<name>", "command": [...]} instead.
adapter_name="_template"
adapter_default_model=""
adapter_default_effort=""
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits dont_ask)

adapter_run() {
  print -u2 -- "adapter _template is not implemented"
  return 2
}
