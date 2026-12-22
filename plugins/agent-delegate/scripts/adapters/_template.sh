# Adapter stub for scripts/agent-run. Contract: README.md "Adapters" and CLAUDE.md.
adapter_name="_template"
adapter_default_model=""
adapter_default_effort=""
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits dont_ask)

adapter_run() {
  # Inputs: AD_PROMPT AD_MODEL AD_EFFORT AD_CWD AD_PERM AD_MAX_TURNS AD_DRY_RUN AD_RESUME_SESSION
  print -u2 -- "adapter _template is not implemented"
  return 2
}
