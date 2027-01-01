# plugins

Claude Code plugins by [xqpmjh](https://github.com/xqpmjh), one directory per plugin under `plugins/`. Skills that are not plugins live in the sibling `xqpmjh/skills` repository.

| Plugin | What it does | Status |
| :--- | :--- | :--- |
| [`prompt-history-bar`](plugins/prompt-history-bar/) | Right-side column of recent prompts in the Claude Code status line | Has its own installer and skill-hub package |
| [`agent-output-formatter`](plugins/agent-output-formatter/) | Per-session toggle for an evidence-bound output contract, with an HTML sub-mode | Kept, not installed (see its `CLAUDE.md`) |
| [`sensitive-info-guard`](plugins/sensitive-info-guard/) | Scans what a commit or push sends out; findings wake the session for triage | Local channel is the skills-dir symlink (see [DEPLOYMENT.md](./DEPLOYMENT.md)); verification status in its README |
| [`agent-delegate`](plugins/agent-delegate/) | Delegates self-contained tasks to local external agent CLIs through one runner and quota ledger, or runs explicit `/agent-delegate:delegate <prompt>` in delegation-first mode (adapters: Qoder CN CLI, DSH headless with vendored QwenWork Connect (third-party connector, excluded from `-a auto`), official Doubao CLI, WorkBuddy via CodeBuddy CLI, OpenCode CLI) | Qoder, DSH/QwenWork, Doubao, WorkBuddy and OpenCode each verified with headless smoke/probe runs (2026-12-22 to 2026-12-31); see its README for dated status and measurements |
| [`session-overseer`](plugins/session-overseer/) | Watches sessions and subagents for stalls, loops, context cliffs, hung compaction and API errors; one status line row and notifications, proposal-only by default | Local checks pass (`tests/run.sh`); wrapper install is opt-in (`install-statusline`); run `plugin-deploy.py status` for this machine |

## Layout

```
.claude-plugin/marketplace.json   marketplace listing every plugin below
DEPLOYMENT.md                     per-plugin local deployment matrix and constraints
scripts/plugin-deploy.py          local deployment status and update entry
.run-plugins/driver.sh            runtime verification entry (run with --help)
plugins/<dir>/                    one plugin: .claude-plugin/plugin.json, its own README.md and CLAUDE.md, tests
```

Each plugin directory is self-contained. Read its `README.md` for install and use, and its `CLAUDE.md` for development rules and test commands. Run its tests from inside that directory.

## Marketplace

```text
/plugin marketplace add xqpmjh/plugins
/plugin install prompt-history-bar@xqpmjh-plugins
```

The repository root is the marketplace (`.claude-plugin/marketplace.json`). Validated with `claude plugin validate`; a local `marketplace add` and install of `prompt-history-bar@xqpmjh-plugins` from it were used on 2026-12-15.

## Deployment

Local deployment channels differ per plugin; the authoritative channel list is `PLUGIN_CHANNELS` in `scripts/plugin_deploy_lib.py`, and [DEPLOYMENT.md](./DEPLOYMENT.md) holds the target agents, audience, channels and update constraints of each plugin. Check or sync existing local deployments from the repository root:

```text
python3 scripts/plugin-deploy.py status
python3 scripts/plugin-deploy.py update [plugin ...]
```

## Local-only material

`local/` is git-ignored and absent from clones: `agent-output-formatter` research records, `sensitive-info-guard/research-report.md`, third-party background material, and a stray screenshot. See the root `CLAUDE.md`.

## Not in this repository

- Plugins that belong to an employer or another organisation stay in their own repositories.
- Plain skills (no hooks, no plugin manifest) go to `xqpmjh/skills`.
