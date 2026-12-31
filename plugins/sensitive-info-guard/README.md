# sensitive-info-guard

One Claude Code plugin, **sensitive-info-guard**. It scans what a `git commit` or `git push` is about to send out, and wakes the session when something looks like personal or credential data. Nothing is blocked, nothing is rewritten, and the report never prints a matched value.

Two layers, deliberately different in nature:

- **Deterministic** (`scripts/scan.sh`): a local denylist of your own literals; credential shapes from `betterleaks` if it is installed (on macOS: `/opt/homebrew/bin/brew install betterleaks`; other platforms: use the betterleaks project's install method; 1.x and 2.x CLIs are supported); and built-in personal-data shapes (`scripts/shapes.awk`, see below).
- **Semantic** (`skills/review`): a three-question triage for what regex cannot see — whose information it is, where it is going, which category it falls in. PIPL appears only as stop criteria.

## Install

Choose one channel; do not install both at once because the installed plugin shadows the symlink and causes a name collision. See root `DEPLOYMENT.md` for the deployment matrix.

### Local live checkout (skills-dir symlink)

For the local setup used by this repository, run this from the repository root to link the checkout instead of installing the marketplace copy (macOS/POSIX shell; on Windows create a junction with `mklink /J %USERPROFILE%\.claude\skills\sensitive-info-guard <repo>\plugins\sensitive-info-guard`):

```bash
ln -s "$PWD/plugins/sensitive-info-guard" ~/.claude/skills/sensitive-info-guard
```

### Marketplace install (other machines)

```
/plugin marketplace add xqpmjh/plugins
/plugin install sensitive-info-guard@xqpmjh-plugins
```

Then write a starter denylist. It collects this machine's login name, real name, home path, host name and global git identity, and prints only the path and the entry count. Run the script from the installation you chose:

```bash
# Local live checkout (through the skills-dir symlink)
bash ~/.claude/skills/sensitive-info-guard/scripts/init-denylist.sh

# Marketplace install
bash ~/.claude/plugins/marketplaces/xqpmjh-plugins/plugins/sensitive-info-guard/scripts/init-denylist.sh
```

`${CLAUDE_PLUGIN_ROOT}` is substituted in skill content, not in a terminal; use the path matching your channel. The file location is printed by the script; set `CLAUDE_PLUGIN_DATA` to change the data directory or `SIG_DENYLIST` to override the path.

The denylist is `<label><TAB><literal>`, one per line. Edit or delete any line. A line without a tab is skipped, so it can never print a value.

## What happens on a commit

`hooks/hooks.json` runs `scripts/scan.sh` as a `PostToolUse` hook on `Bash`, filtered by `if: Bash(git*commit*)` and `Bash(git*push*)`, with `asyncRewake: true`. On matches the script prints file and rule label and exits 2, which wakes the session with the findings attached.

- **commit** scans what `HEAD` introduces relative to its first parent (`git diff HEAD^..HEAD`); a root commit uses `git show --root`.
- **push** scans the commits every `git push` in the command just sent. With explicit refspecs on a configured remote (for example `git push origin other`) it reads each pushed branch's remote-tracking reflog (`refs/remotes/<remote>/<branch>@{1}..`); `@` and `HEAD` destinations resolve to the current branch and `heads/x` normalizes to `x`. When that earlier entry is absent (a new remote branch) or the destination has no remote-tracking ref, it scans from the parent of the oldest commit not already on the remote — using remote refs this command did not update plus the previous values of refs it did update, or the empty tree — through the pushed ref, so all commits on a new branch (including stacked or same-tip new branches pushed together) are covered; if no outgoing commit can be determined it falls back instead of scanning nothing. Compound commands (`&&`, `;`, newlines) are split respecting quotes and ANSI-C `$'...'` strings, redirections are dropped, heredoc bodies at a shell command (`bash`, `sh`, `zsh`, ...) are parsed as commands and other heredoc bodies are skipped up to `<<`/`<<-` delimiters, and every push is scanned; an unfound heredoc delimiter is treated as a parse failure and the remaining text is rescanned as commands. Deleting a remote branch sends no commits and is skipped only when every push in the command deletes, the command parsed cleanly, and no push option such as `--all`, `--mirror`, `--tags` or `--follow-tags` requires a fallback. `--all` and `--mirror` also scan the local branches being sent with each branch's remote-tracking baseline; `--tags` scans local tags, `--follow-tags` scans annotated tags reachable from the pushed tips, and explicit refspecs are still scanned alongside the fallback. `--repo`/`--repo=` supplies the destination when no positional repository is given (a positional repository wins); up to 50 branches and 50 tags are enumerated per push within a 5-second enumeration budget, refs the remote already has are skipped, and when the target cap, time limit or 200-file cap truncates the scan the report states that not all files or refs were scanned. Shell wrappers (`{`, `then`, `do`, `else`, `!`, `time`, `env`, `command`) are stripped before matching, pushed refs are resolved to object IDs, and `git -C <other> push` is scanned in the pushed repository rather than the hook working directory. When one command pushes to several repositories, each repository's `.sensitive-info-guard-ignore` applies only to its own files and reported paths are prefixed with the repository path. A bare push, an unparseable command or a missing `python3` falls back to the upstream reflog (`@{u}@{1}..@{u}`), then `HEAD^..HEAD` or the root commit.
- Removed lines are not scanned; the concern is what goes out, not what goes away.
- Unstaged and untracked files are not scanned, because a commit or push is not sending them.

Every path other than "found matches" exits 0: no repository, missing `jq`, missing `git`, missing denylist, malformed payload, unreadable tool. A broken scanner cannot block a commit.

## Built-in personal-data shapes

`scripts/shapes.awk` flags six shapes in added lines. It uses no external tool, and the report carries only the file and the label:

| Label | Matches | Tightening against false positives |
| :--- | :--- | :--- |
| `cn-mobile` | 11 digits with an assigned mainland prefix | whole alphanumeric token only, so hex hashes and longer numbers do not match; 140-144 are 13-digit IoT prefixes and are not matched |
| `cn-id-card` | 18-character resident ID | valid birth date and the mod 11-2 check character |
| `bank-card` | 16 or 19 digits starting 3-6 | Luhn check; one repeated digit is skipped; the leading-digit limit keeps 19-digit snowflake ids out |
| `email` | `local@domain` with a real TLD | skips `git@...`, `noreply`/`no-reply`, `example.com`/`.org`/`.net`, `.test`/`.invalid`/`.localhost`, and placeholders (`.tld`, `.local`, `.lan`, `.localdomain`, `domain.*`, `your-domain.*`, `yourdomain.*`) |
| `ipv4` | dotted quad, octets 0-255, no leading zeros | skips loopback, `0.x`, 224 and above, documentation ranges, and quads inside a longer token (`v1.2.3.4`, `1.2.3.4.5`) |
| `mac-address` | six colon-separated hex pairs | skips all-`00` and all-`ff` |

Private-range IPv4 addresses are reported on purpose: an employer's internal address in a public repository is a case the semantic pass triages. To silence a shape, set `SIG_SHAPES_OFF` to a space-separated label list (for example `SIG_SHAPES_OFF="email ipv4"`) in the environment Claude Code starts with — exporting it inside a tool call does not reach the hook — which applies to every repository in the session; or add a `.sensitive-info-guard-ignore` file at a repository's root with labels separated by whitespace, one or more per line (`#` starts a comment; for example `ipv4`), which applies to that repository only. Unknown lines in the ignore file are ignored, and the file is never printed.

Rules from a WAF response-body ruleset that only make sense on a whole JSON value were not carried over (passport, social credit code, car plate, `H`/`M` pass numbers, street address): in free text they match ordinary words and hashes.

## The skill

`/sensitive-info-guard:review` is `disable-model-invocation: true` — it runs on the hook's wake message or when you ask. It re-runs the deterministic scan when needed, then triages each hit:

| Question | Answers |
| :--- | :--- |
| Whose information? | you / someone else / an employer |
| Where is it going? | private repo / public repo / outside or abroad |
| Which category? | credential / your literal / others' personal data / employer-internal / semantic trace |

Three cases stop and hand the decision back: sensitive personal information (PIPL Art. 28), others' personal data going to an overseas recipient (Art. 38–40), and provenance that cannot be determined. Your own information in a private repo produces no prompt — that is hygiene, not law.

## Limits

- **betterleaks suppresses synthetic values.** A fabricated token with low entropy is reported as "no leaks found". Tests use a random 36-character GitHub-token shape for this reason.
- **Only commands run through the `Bash` tool are seen.** A commit typed with the `!` prefix, or run in another terminal, bypasses the hook.
- **The model already has the content.** Anything read into the session has left the machine. This plugin checks what is written out, not what was read in.
- **Shapes are regex plus checksum, not proof.** A test fixture with a valid-looking number is reported like a real one; the semantic pass decides. Dashed phone numbers and 15-digit legacy IDs are not matched.
- **At most 200 changed files per commit are scanned.** Beyond that the scan stops and reports that later files were not scanned; split very large commits if that matters.
- **The hook filter is textual.** Any command containing `commit` or `push` runs the matching handler, so `git stash push` or `git config commit.gpgsign false` can re-scan `HEAD` and re-report a match that is already committed. The report names the commit, so an old hash means nothing new went out.
- **Verified in a live session on 2026-12-09**, installed as a skills-dir plugin through a symlink in `~/.claude/skills/`: a commit adding a `ghp_` token woke the session with `sig-wake-test.txt  github-pat`; a commit made from a subdirectory woke with the file; `git status` and `ls` woke nothing; a compound command (`tok=… && git add … && git commit …`) also matched. Wake delivery is asynchronous and can lag by seconds to a couple of minutes.
- **Push mode was not covered by that live run.** The push-shaped command that woke it did not complete, so the old `@{u}..HEAD` range was still non-empty; a completed push empties it. Push mode is now covered by `tests/run.sh` section 12 against a local bare remote.
- **Marketplace install was exercised on 2026-12-28** and then uninstalled to keep the local skills-dir symlink channel; the two must not coexist (name collision, installed plugin takes precedence).

## Tests

```
bash tests/run.sh
shellcheck -S warning scripts/scan.sh scripts/init-denylist.sh scripts/paths.sh tests/run.sh
python3 -m py_compile scripts/push_targets.py
claude plugin validate .
```

`tests/run.sh` (with push-mode sections sourced from `tests/push-cases.sh`) builds throwaway repositories under `$TMPDIR`, uses its own denylist, and asserts that a matched value never appears in the output. The betterleaks case is skipped when that binary is absent.

Environment variables: `SIG_DENYLIST` (denylist path), `CLAUDE_PLUGIN_DATA` (data directory), `CLAUDE_PLUGIN_ROOT` (plugin directory, set by the harness).
