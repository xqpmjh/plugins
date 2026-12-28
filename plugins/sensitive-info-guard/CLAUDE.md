# CLAUDE.md

## What this is

One Claude Code plugin, **sensitive-info-guard** (this directory, `plugins/sensitive-info-guard/` in the `xqpmjh/plugins` monorepo). It scans the diff a `git commit` or `git push` is about to send out and wakes the session when it finds personal literals or credential shapes. Repository-level rules are in the root `CLAUDE.md`.

It is independent of the official `security-guidance` plugin on purpose: no shared files, no shared state directory, no writes to `~/.claude/claude-security-guidance.md`. The two plugins never read each other, so upgrading one cannot change the other's behaviour.

## Commands

```
bash tests/run.sh                                          # prints "N passed, M failed"; exit 1 on failure
shellcheck -S warning scripts/scan.sh scripts/init-denylist.sh scripts/paths.sh tests/run.sh
python3 -m py_compile scripts/push_targets.py
claude plugin validate .
```

There is no single-test runner; `tests/run.sh` is linear, each numbered section independent; sections 17-39 live in `tests/push-cases.sh` and are sourced by `run.sh`. All repositories, denylists and payloads are created under a `mktemp -d` directory and removed on exit, so the suite never touches a real repository or the real denylist.

## Architecture

- `scripts/scan.sh` — the deterministic layer's driver. Reads PostToolUse JSON on stdin (`tool_input.command`, `cwd`), picks commit or push mode from the command text, and scans added lines only. Exits 2 with findings on stderr to wake the session; exits 0 on every other path. Push refspec parsing delegates to `scripts/push_targets.py` via `python3 -I`.
- `scripts/push_targets.py` — Python push-target resolver invoked by `scan.sh` (`SIG_CMD` in the environment); prints `range` (with repository path and resolved hex range), `show`, `tip`, `skip` and `fallback` lines for the pushed refs.
- `scripts/shapes.awk` — third deterministic layer: mobile, resident ID (date + check character), bank card (Luhn), email, IPv4, MAC, run over the added-line files. Prints `<file index><TAB><label>`; `scan.sh` maps the index back to a path. Labels are skipped via `SIG_SHAPES_OFF` (session-wide) or a `.sensitive-info-guard-ignore` file at the repository root, labels separated by whitespace (one or more per line), `#` starts a comment.
- `scripts/init-denylist.sh` — writes a starter denylist from local identity with mode 600. Prints the path and the entry count, never a value. Refuses to overwrite without `--force`.
- `scripts/paths.sh` — shared default `DATA`/`DENYLIST` resolution sourced by `scan.sh` and `init-denylist.sh`; keep both readers on this one definition.
- `hooks/hooks.json` — two PostToolUse handlers on `Bash`, `if: Bash(git*commit*)` and `Bash(git*push*)`, both `asyncRewake: true`, timeout 120.
- `skills/review/SKILL.md` — `disable-model-invocation: true`. The semantic layer: three-question triage, PIPL as stop criteria only.

## Invariants

- **Never print a matched value.** The report carries a path and a rule label. `tests/run.sh` asserts each finding's value is absent from the output; keep that assertion when adding a finding type.
- **Never block.** Every failure path — no repository, missing `jq`, missing `git`, missing denylist, malformed payload, missing `betterleaks` — exits 0. A scanner that fails must be silent, not obstructive. Exit 2 on findings only wakes the session (`asyncRewake`); it does not veto the commit or push.
- **A denylist line without a tab is skipped.** The label is what gets printed; a malformed line would otherwise print the literal itself.
- **Scan added lines only.** The diff is cut at the first `@@` hunk header so file headers (`+++ b/…`) never reach the `^\+` filter, then the leading `+` is stripped. Removed lines are out of scope: the risk is what goes out.
- **No network, no model call in the scripts.** The scripts run on every commit; they must stay fast and offline.
- **Do not wire this to the Stop hook.** Stop fires every turn and the `if` filter is not evaluated there, so it would rescan unrelated turns and cannot target commits.
- **`shapes.awk` must run on the macOS BWK awk.** No regex intervals (`{n}`), no backreferences, no gawk-only functions; length and character checks are done by hand. Test values are assembled at run time so `tests/run.sh` holds no complete match for the scanner to flag on this repository's own commits.
- **The ignore file only filters labels.** A line that names no known label matches nothing; it is never printed or used as a pattern.

## Things that will trip you up

- **Wake delivery is asynchronous.** A scan started by a commit can reach the session seconds to a couple of minutes later. Tests that wait a few seconds and see nothing prove nothing; confirm with a marking log or wait longer.
- **A wake can come from a command that never pushed.** The `if` filter is textual, so one command string containing `git` and `push` (for example `git log … "--- unpushed:"`) starts a push-mode scan whose report names the current `HEAD`, not a new push. Check the triggering command before concluding that two handlers fired.
- **Paths are root-relative and literal.** `git diff`/`git show` print paths from the repository root, so `added_lines` passes `":(literal,top)$1"` as the pathspec; a bare `"$1"` is resolved against the current directory and silently matches nothing when the commit was made from a subdirectory, while `:/` still treats glob characters as wildcards.
- **Push mode scans after the push.** PostToolUse runs once the push is done, so `@{u}..HEAD` is empty. A Python helper (when `python3` is available) splits the command text on shell separators (including newlines, respecting quotes and decoding ANSI-C `$'...'`), drops redirections with their target, strips leading shell wrappers (`{`, `then`, `do`, `else`, `!`, `time`, `env`, `command`), scans every `git push`, not just the last, and resolves refs to object IDs before emitting ranges. Every range and repo-scoped fallback carries the resolved repository path, so `git -C <other> push` is scanned in `<other>` rather than in the hook cwd; `scan.sh` validates the repository, hex range and tip fields before using them. Unsupported push options (`--all`, `--mirror`, `--tags`, `--follow-tags`) add a repository fallback without dropping explicit refspecs and resolve the effective remote (`--repo`/`--repo=`, then `branch.<name>.pushRemote`, `remote.pushDefault`, `branch.<name>.remote`, `origin`); they enumerate up to 50 local branches (`--all`/`--mirror`) and up to 50 tags (`--tags` all, `--follow-tags` only annotated tags reachable from pushed tips) as separate `enum` ranges, skipping refs the remote already has and ordering newest first. Enumerated branches use their `refs/remotes/<remote>/<branch>` reflog range and all enumerated branch refs are added to `updated_refs` before any base is computed; when the destination is not a configured remote, enumerated targets use the empty-tree range so they are still scanned. Explicit and fallback ranges precede enum ranges; if either 50-target cap drops a ref, an `incomplete` line makes `scan.sh` report that not all pushed refs were scanned (exit 2). A `git push` segment the parser cannot recognize or a malformed refspec falls back rather than skipping. When a command pushes to more than one repository, `scan.sh` collects files and runs the shapes layer once per repository with that repository's own ignore file, and prefixes reported paths with the repository path. An unterminated quote or heredoc marks the parse failed. Heredoc bodies for shell commands (`bash`/`sh`/`zsh`/`dash`/`ksh`/`mksh`/`fish`/`ash`, detected from the line's words) are split as commands and scanned too; bodies for other commands are skipped up to their `<<`/`<<-` delimiter (tabs allowed for `<<-`), and a delimiter that is never found marks the parse failed and rescans the remaining text as ordinary commands rather than discarding it. The newline branch always handles pending heredocs even after `;`/`&&` separators. For explicit refspecs on a configured remote it normalizes `@`/`HEAD`/`heads/x` destinations and scans the remote-tracking reflog range (`refs/remotes/<remote>/<branch>@{1}..`); with no earlier reflog entry (new branch) or no remote-tracking ref it runs one `git rev-list --first-parent <tip> --not ...` against the remote refs this command did not update plus the old values (`@{1}`) of updated refs, and scans from the oldest outgoing commit's parent (or the empty tree) through the pushed or local source ref, so a new branch pushed with siblings or stacked branches covers every outgoing commit. If that rev-list yields no outgoing commit, the refspec falls back rather than scanning nothing. Deletions (`--delete`, `:branch`) send no commits; `skip` is printed only when every push deletes and the command parsed cleanly with no fallback. A bare push, a parse failure or an unresolved refspec falls back to `@{u}@{1}..@{u}`, then `HEAD^..HEAD` or `HEAD`; a missing `python3` takes the same fallback.
- **At most 200 changed files are scanned.** `n -gt 200` stops collection; when truncation occurs the report or stderr says later files were not scanned.
- **The `if` filter is textual.** `git stash push` and `git config commit.gpgsign false` both match and re-scan `HEAD`, so an old commit hash in the report can mean a re-report rather than a new leak.
- `betterleaks` suppresses low-entropy values: a fabricated `ghp_` plus repeated characters reports "no leaks found". The secret test uses a random 36-character token for that reason.
- `betterleaks` changed its CLI and JSON shape in 2.x: 1.x uses `dir --report-format json --report-path -` with `.File`/`.RuleID`; 2.x uses `--silent -o -` with `.findings[].location.path`/`.rule_id`. `scan.sh` branches on `--version`.
- Run through the `Bash` tool, a commit inside a compound command still matches `Bash(git*commit*)` (verified: `tok=… && git add … && git commit …` fired the hook); a commit typed with the `!` prefix does not reach the hook at all.
- `CLAUDE_PLUGIN_ROOT` is version-specific (it changes when the plugin updates) and `${CLAUDE_PLUGIN_DATA}` is `~/.claude/plugins/data/<id>/`, which survives updates. Never persist a denylist under the plugin root.
- The macOS `/bin/bash` 3.2 constraint applies: no associative arrays, no `mapfile`, no `${var,,}`.
- The bash 3.2 target above covers the existing plugin scripts; new one-off shell commands follow the global zsh preference.
