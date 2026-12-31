#!/usr/bin/env bash
# Runtime verification entry for the plugins monorepo.
# Usage: .run-plugins/driver.sh [--help]
# Exit codes: 0 all checks pass; 1 a check failed; 2 usage error; 3 prerequisite missing (BLOCKED).
# Coverage:
#   - scripts/check-marketplace-sync.py: plugin manifests agree with the root marketplace
#   - scripts/test_plugin_deploy.py: deployment library/CLI tests
#   - scripts/test_statusline_protocol.py: overseer wrapper + prompt-history-bar extra-row contract
#   - plugins/session-overseer/tests/run.sh: session-overseer syntax check and tests
#   - repository invariant not covered by project tests: no plugin-local marketplace file
# Not covered: claude plugin validate (needs the claude CLI), other plugin test suites,
# live TUI statusLine refresh, OS desktop notifications.
# Prerequisites: bash and python3. POSIX environment (macOS/Linux); on Windows use Git Bash or WSL.
# Temporary state and bytecode caches stay under $TMPDIR (or /tmp).

set -eu

usage() {
    printf '%s\n' \
        'Usage: .run-plugins/driver.sh [--help]' \
        '' \
        'Runs the repository checks for the plugins monorepo:' \
        '  1. python3 scripts/check-marketplace-sync.py' \
        '  2. python3 -I -B scripts/test_plugin_deploy.py' \
        '  3. python3 -I -B scripts/test_statusline_protocol.py' \
        '  4. bash plugins/session-overseer/tests/run.sh' \
        '  5. no plugin-local .claude-plugin/marketplace.json exists' \
        '' \
        'Exit codes: 0 all checks pass; 1 a check failed; 2 usage error;' \
        '            3 prerequisite missing (BLOCKED).' \
        'Not covered: claude plugin validate, other plugin test suites,' \
        'live TUI statusLine refresh, OS desktop notifications.' \
        'Prerequisites: bash, python3; POSIX environment (macOS/Linux).'
}

if [ "$#" -gt 0 ]; then
    if [ "$#" -eq 1 ] && { [ "$1" = "--help" ] || [ "$1" = "-h" ]; }; then
        usage
        exit 0
    fi
    usage >&2
    exit 2
fi

for tool in python3 bash mktemp; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf 'BLOCKED: required tool not found: %s\n' "$tool" >&2
        exit 3
    fi
done

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
RUN_TMP=$(mktemp -d "${TMPDIR:-/tmp}/plugins-run.XXXXXX")
cleanup() {
    if [ -n "${RUN_TMP:-}" ] && [ -d "$RUN_TMP" ]; then
        rm -rf -- "$RUN_TMP"
    fi
}
trap cleanup EXIT INT TERM HUP

export PYTHONDONTWRITEBYTECODE=1
export PYTHONPYCACHEPREFIX="$RUN_TMP/pycache"

cd "$REPO_ROOT"

run_check() {
    label=$1
    shift
    printf '==> %s\n' "$label"
    if "$@"; then
        printf '    ok: %s\n' "$label"
    else
        status=$?
        printf 'FAIL: %s (exit %s); rerun the command above for details\n' "$label" "$status" >&2
        exit "$status"
    fi
}

check_plugin_local_marketplaces() {
    bad=0
    for candidate in plugins/*/.claude-plugin/marketplace.json; do
        if [ -e "$candidate" ]; then
            printf 'FAIL: plugin-local marketplace file present: %s\n' "$candidate" >&2
            bad=1
        fi
    done
    return "$bad"
}

run_check "marketplace sync (scripts/check-marketplace-sync.py)" \
    python3 -B scripts/check-marketplace-sync.py
run_check "deployment tests (scripts/test_plugin_deploy.py)" \
    python3 -I -B scripts/test_plugin_deploy.py
run_check "statusline protocol (scripts/test_statusline_protocol.py)" \
    python3 -I -B scripts/test_statusline_protocol.py
run_check "session-overseer tests (plugins/session-overseer/tests/run.sh)" \
    bash plugins/session-overseer/tests/run.sh
run_check "no plugin-local marketplace file" check_plugin_local_marketplaces

printf 'all checks passed\n'
