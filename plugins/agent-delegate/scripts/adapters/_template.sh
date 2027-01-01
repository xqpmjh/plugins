# Adapter stub for scripts/agent-run. Contract: README.md "Adapters" and CLAUDE.md.
adapter_name="_template"
adapter_default_model=""
adapter_default_effort=""
adapter_default_permission="accept_edits"
adapter_allowed_permissions=(accept_edits dont_ask)
# Optional: adapter_fallback_models=("provider/model" ...) tried in order when -m is omitted and an attempt fails.
# Optional: adapter_auto_exclude="<reason>" makes `-a auto` skip this adapter; explicit `-a <name>` still works.

adapter_run() {
  # Inputs: AD_PROMPT AD_MODEL AD_EFFORT AD_CWD AD_PERM AD_MAX_TURNS AD_DRY_RUN AD_RESUME_SESSION
  print -u2 -- "adapter _template is not implemented"
  return 2
}

# Optional: adapter_balance prints one JSON object
# {"available":true,"remaining":<number>,"total":<number|null>,"used":<number|null>,"source":"<name>"}
# or {"available":false,"error":"<reason>"}; it is read by `--credits` and `-a auto`.
