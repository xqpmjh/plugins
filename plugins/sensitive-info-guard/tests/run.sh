#!/bin/bash
# sensitive-info-guard tests — drives scripts/scan.sh against throwaway repositories.
# No network, no real denylist, no betterleaks requirement (that case is skipped).

set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
HOOK="${HERE}/../scripts/scan.sh"
TOP=$(mktemp -d "${TMPDIR:-/tmp}/sig-test.XXXXXX") || exit 1
trap 'rm -rf "$TOP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*" >&2; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else bad "$1: expected [$3], got [$2]"; fi; }
expect_contains() { case "$2" in *"$3"*) ok ;; *) bad "$1: missing [$3] in [$2]" ;; esac; }
expect_absent() { case "$2" in *"$3"*) bad "$1: found [$3]" ;; *) ok ;; esac; }
expect_empty() { if [ -z "$2" ]; then ok; else bad "$1: expected empty, got [$2]"; fi; }

LITERAL="alice-secret-login"
DENY="${TOP}/denylist.txt"
printf '# comment\nown-login\t%s\nhome-path\t/Users/%s\n' "$LITERAL" "$LITERAL" >"$DENY"

# newrepo NAME — fresh repo with one identity commit, printed on stdout.
newrepo() {
  local d="${TOP}/$1"
  mkdir -p "$d" || exit 1
  (
    cd "$d" || exit 1
    git init -q .
    git config user.name tester
    git config user.email tester@example.invalid
    git config commit.gpgsign false
    printf 'base\n' >base.txt
    git add base.txt
    git commit -q -m base
  )
  printf '%s' "$d"
}

# run_hook REPO [COMMAND] — runs the scanner with a PostToolUse payload.
run_hook() {
  local repo=$1 cmd=${2:-git commit -m x}
  printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s"}' "$cmd" "$repo" \
    | SIG_DENYLIST="${SIG_DENYLIST-$DENY}" "$HOOK" 2>&1
  return $?
}

# --- 1. not a git repository ------------------------------------------------
plain="${TOP}/plain"
mkdir -p "$plain"
out=$(printf '{"tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$plain" | SIG_DENYLIST="$DENY" "$HOOK" 2>&1)
rc=$?
expect_eq "not a repo rc" "$rc" 0
expect_empty "not a repo output" "$out"

# --- 2. clean commit --------------------------------------------------------
r=$(newrepo clean)
printf 'nothing sensitive here\n' >"$r/notes.md"
(cd "$r" && git add notes.md && git commit -q -m add-notes)
out=$(run_hook "$r"); rc=$?
expect_eq "clean rc" "$rc" 0
expect_empty "clean output" "$out"

# --- 3. owner literal in an added line --------------------------------------
r=$(newrepo lit)
printf 'example host is %s.internal\n' "$LITERAL" >"$r/host.md"
(cd "$r" && git add host.md && git commit -q -m add-host)
out=$(run_hook "$r"); rc=$?
expect_eq "literal rc" "$rc" 2
expect_contains "literal names file" "$out" "host.md"
expect_contains "literal names rule" "$out" "own-login"
expect_absent "literal value not printed" "$out" "$LITERAL"

# --- 4. literal only in a removed line --------------------------------------
r=$(newrepo removed)
printf 'old %s value\n' "$LITERAL" >"$r/x.md"
(cd "$r" && git add x.md && git commit -q -m add)
printf 'clean now\n' >"$r/x.md"
(cd "$r" && git add x.md && git commit -q -m remove)
out=$(run_hook "$r"); rc=$?
expect_eq "removed-literal rc" "$rc" 0
expect_empty "removed-literal output" "$out"

# --- 5. denylist missing ----------------------------------------------------
r=$(newrepo nodeny)
printf 'example host is %s.internal\n' "$LITERAL" >"$r/host.md"
(cd "$r" && git add host.md && git commit -q -m add-host)
out=$(run_hook "$r" "git commit -m x")
SIG_MISSING="${TOP}/nope.txt"
out=$(printf '{"tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$r" | SIG_DENYLIST="$SIG_MISSING" "$HOOK" 2>&1)
rc=$?
expect_eq "missing denylist rc" "$rc" 0
expect_empty "missing denylist output" "$out"

# --- 6. malformed payloads --------------------------------------------------
out=$(printf 'not json' | SIG_DENYLIST="$DENY" "$HOOK" 2>&1); rc=$?
expect_eq "garbage stdin rc" "$rc" 0
expect_empty "garbage stdin output" "$out"

out=$(printf '' | SIG_DENYLIST="$DENY" "$HOOK" 2>&1); rc=$?
expect_eq "empty stdin rc" "$rc" 0

out=$(printf '{"tool_input":{"command":"ls -la"},"cwd":"/tmp"}' | SIG_DENYLIST="$DENY" "$HOOK" 2>&1); rc=$?
expect_eq "unrelated command rc" "$rc" 0
expect_empty "unrelated command output" "$out"

# --- 7. malformed denylist line is skipped, not leaked ----------------------
r=$(newrepo malformed)
printf 'line with %s here\n' "$LITERAL" >"$r/m.md"
(cd "$r" && git add m.md && git commit -q -m add)
wald="${TOP}/weird-denylist.txt"
printf '%s\n' "$LITERAL" >"$wald"
out=$(printf '{"tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$r" | SIG_DENYLIST="$wald" "$HOOK" 2>&1)
rc=$?
expect_eq "malformed denylist rc" "$rc" 0
expect_absent "malformed denylist leaks nothing" "$out" "$LITERAL"

# --- 8. push mode with no upstream falls back to HEAD -----------------------
r=$(newrepo push)
printf 'host %s\n' "$LITERAL" >"$r/p.md"
(cd "$r" && git add p.md && git commit -q -m add-push)
out=$(run_hook "$r" "git push origin main"); rc=$?
expect_eq "push no-upstream rc" "$rc" 2
expect_contains "push names file" "$out" "p.md"

# --- 9. credential shape via betterleaks (skipped when absent) --------------
if command -v betterleaks >/dev/null 2>&1; then
  r=$(newrepo secret)
  tok="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)"
  printf 'GITHUB_TOKEN=%s\n' "$tok" >"$r/s.txt"
  (cd "$r" && git add s.txt && git commit -q -m add-secret)
  out=$(run_hook "$r"); rc=$?
  expect_eq "secret rc" "$rc" 2
  expect_contains "secret rule id" "$out" "github-pat"
  expect_absent "secret value not printed" "$out" "$tok"
else
  printf 'SKIP: betterleaks not installed\n'
fi

# --- 10. init-denylist ------------------------------------------------------
init="${HERE}/../scripts/init-denylist.sh"
ideny="${TOP}/init/denylist.txt"
mkdir -p "$(dirname "$ideny")"
out=$(SIG_DENYLIST="$ideny" bash "$init" 2>&1); rc=$?
expect_eq "init rc" "$rc" 0
if [ -f "$ideny" ]; then ok; else bad "init wrote no file"; fi
if grep -Fq -- "$(id -un 2>/dev/null)" <<<"$out"; then
  bad "init output leaks the login name"
else
  ok
fi
expect_eq "init file mode" "$(stat -f %Lp "$ideny" 2>/dev/null)" 600
entries=$(awk -F'\t' '!/^#/ && NF >= 2 && length($2) > 0' "$ideny" | wc -l | tr -d ' ')
expect_contains "init reports the real entry count" "$out" "(${entries} entries)"
out=$(SIG_DENYLIST="$ideny" bash "$init" 2>&1); rc=$?
expect_eq "init refuses to overwrite" "$rc" 1
out=$(SIG_DENYLIST="$ideny" bash "$init" --force 2>&1); rc=$?
expect_eq "init --force rc" "$rc" 0

# --- 11. commit scanned from a subdirectory ---------------------------------
r=$(newrepo subdir)
mkdir -p "$r/pkg"
printf 'x %s y\n' "$LITERAL" >"$r/pkg/s.md"
(cd "$r" && git add pkg/s.md && git commit -q -m add-sub)
out=$(run_hook "$r"); rc=$?
expect_eq "subdir root rc" "$rc" 2
out=$(run_hook "$r/pkg"); rc=$?
expect_eq "subdir cwd rc" "$rc" 2
expect_contains "subdir names file" "$out" "pkg/s.md"
expect_absent "subdir value not printed" "$out" "$LITERAL"

# --- 12. push scanned after the push completed ------------------------------
r=$(newrepo pushdone)
bare="${TOP}/origin.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
printf 'x %s y\n' "$LITERAL" >"$r/leak.md"
(cd "$r" && git add leak.md && git commit -q -m leak && git push -q 2>/dev/null)
out=$(run_hook "$r" "git push"); rc=$?
expect_eq "push-after-push rc" "$rc" 2
expect_contains "push-after-push names file" "$out" "leak.md"
expect_absent "push-after-push value not printed" "$out" "$LITERAL"

# --- 13. non-ASCII filename -------------------------------------------------
r=$(newrepo unicode)
printf 'x %s y\n' "$LITERAL" >"$r/café.md"
(cd "$r" && git add "café.md" && git commit -q -m add-unicode)
out=$(run_hook "$r"); rc=$?
expect_eq "unicode filename rc" "$rc" 2
expect_contains "unicode filename named" "$out" "café.md"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
