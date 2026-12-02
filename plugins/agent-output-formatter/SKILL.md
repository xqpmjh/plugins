---
name: agent-output-formatter
description: Toggle the agent-output-formatter output contract for this session, its auto-start switch, and the HTML sub-mode. The toggle itself is performed by the agent-output-formatter UserPromptSubmit hook.
argument-hint: "[on|off|status|auto on|auto off|html on|html off]"
disable-model-invocation: true
---

The agent-output-formatter plugin's UserPromptSubmit hook processes this command before this text reaches you and reports the result as additional context in this same turn, in a block that starts with `[agent-output-formatter]`.

Report that result to the user in one or two sentences, stating exactly what the block says (session state, source, html, auto, and anything it says did not apply). If this turn contains no `[agent-output-formatter]` block, tell the user the toggle failed because the agent-output-formatter hook did not run, so the agent-output-formatter state is unknown; do not claim agent-output-formatter is on or off. Do nothing else in this turn.
