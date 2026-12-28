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
login=$(id -un 2>/dev/null)
if [ -n "$login" ]; then
  case "$out" in *"$login"*) bad "init output leaks the login name" ;; *) ok ;; esac
else
  ok
fi
expect_eq "init file mode" "$(stat -f %Lp "$ideny" 2>/dev/null)" 600
entries=$(awk -F'\t' '!/^#/ && NF >= 2 && length($2) > 0' "$ideny" | wc -l | tr -d ' ')
expect_contains "init reports the real entry count" "$out" "(${entries} entries)"
out=$(SIG_DENYLIST="$ideny" bash "$init" 2>&1); rc=$?
expect_eq "init refuses to overwrite" "$rc" 1
chmod 644 "$ideny"
out=$(SIG_DENYLIST="$ideny" bash "$init" --force 2>&1); rc=$?
expect_eq "init --force rc" "$rc" 0
expect_eq "init --force mode" "$(stat -f %Lp "$ideny" 2>/dev/null)" 600

# Both scripts resolve the same default denylist path when no override is set.
dhome="${TOP}/default-home"
mkdir -p "$dhome"
out=$(CLAUDE_PLUGIN_DATA='' SIG_DENYLIST='' HOME="$dhome" bash "$init" 2>&1); rc=$?
default_deny="$dhome/.claude/plugins/data/sensitive-info-guard/denylist.txt"
expect_eq "default init rc" "$rc" 0
if [ -f "$default_deny" ]; then ok; else bad "default init wrote no file at the shared path"; fi
printf 'own-login\t%s\n' "$LITERAL" >"$default_deny"
chmod 600 "$default_deny"
r=$(newrepo default-path)
printf 'default path %s\n' "$LITERAL" >"$r/default.md"
(cd "$r" && git add default.md && git commit -q -m add-default)
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$r" \
  | CLAUDE_PLUGIN_DATA='' SIG_DENYLIST='' HOME="$dhome" "$HOOK" 2>&1); rc=$?
expect_eq "default path scan rc" "$rc" 2
expect_contains "default path scan rule" "$out" "own-login"

# A missing shared path helper must not turn a clean skip into a hook error.
r=$(newrepo missinghelper)
printf 'x %s y\n' "$LITERAL" >"$r/x.md"
(cd "$r" && git add x.md && git commit -q -m x)
broken="${TOP}/broken-scripts"
mkdir -p "$broken"
cp "${HERE}/../scripts/scan.sh" "$broken/scan.sh"
out=$(printf '{"tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$r" \
  | bash "$broken/scan.sh" 2>&1); rc=$?
expect_eq "missing paths helper rc" "$rc" 0
expect_empty "missing paths helper output" "$out"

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

# --- 14. personal-data shapes ------------------------------------------------
# Values are assembled at run time so this file itself holds no complete match.
mob="138""12345678"
idp="1101051949123100"
id="${idp}2$(awk -v p="${idp}2" 'BEGIN { split("7 9 10 5 8 4 2 1 6 3 7 9 10 5 8 4 2", w, " "); for (i = 1; i <= 17; i++) s += substr(p, i, 1) * w[i]; print substr("10X98765432", s % 11 + 1, 1) }')"
badid="${idp}2$(awk -v p="${idp}2" 'BEGIN { split("7 9 10 5 8 4 2 1 6 3 7 9 10 5 8 4 2", w, " "); for (i = 1; i <= 17; i++) s += substr(p, i, 1) * w[i]; print (substr("10X98765432", s % 11 + 1, 1) == "5" ? 6 : 5) }')"
cp15="622202000000123"
card="${cp15}$(awk -v p="$cp15" 'BEGIN { for (i = 15; i >= 1; i--) { d = substr(p, i, 1); if ((15 - i) % 2 == 0) { d *= 2; if (d > 9) d -= 9 } s += d } print (10 - s % 10) % 10 }')"
mail="alice@corp-mail""-demo.cn"
ip="172.16.""9.9"
mac="3c:22:fb:""1a:2b:3c"
m140="140""12345678"
feb="11010519490231002"
febid="${feb}$(awk -v p="$feb" 'BEGIN { split("7 9 10 5 8 4 2 1 6 3 7 9 10 5 8 4 2", w, " "); for (i = 1; i <= 17; i++) s += substr(p, i, 1) * w[i]; print substr("10X98765432", s % 11 + 1, 1) }')"

r=$(newrepo shapes)
printf 'call %s now\n' "$mob" >"$r/mobile.md"
printf 'id %s ok\n' "$id" >"$r/idcard.md"
printf 'card=%s\n' "$card" >"$r/card.md"
printf 'contact %s\n' "$mail" >"$r/email.md"
printf 'host %s\n' "$ip" >"$r/ip.md"
printf 'nic %s\n' "$mac" >"$r/mac.md"
printf 'link mac:%s\n' "$mac" >"$r/mac-label.md"
(cd "$r" && git add . && git commit -q -m shapes)
out=$(run_hook "$r"); rc=$?
expect_eq "shapes rc" "$rc" 2
for pair in mobile.md:cn-mobile idcard.md:cn-id-card card.md:bank-card email.md:email ip.md:ipv4 mac.md:mac-address mac-label.md:mac-address; do
  expect_contains "shape ${pair%%:*}" "$out" "${pair%%:*}  ${pair##*:}"
done
for v in "$mob" "$id" "$card" "$mail" "$ip" "$mac"; do
  expect_absent "shape value not printed" "$out" "$v"
done

# Near-misses that must stay silent.
r=$(newrepo shapes-clean)
{
  printf 'bad checksum %s\n' "$badid"
  printf 'snowflake 1234567890123456789 and ts 1733900000123\n'
  printf 'sha 3f9a1b2c4d5e6f708192a3b4c5d6e7f801234567\n'
  printf 'luhn-fail %s%s\n' "$cp15" "$(( ( ${card#"$cp15"} + 1 ) % 10 ))"
  printf 'version v1.2.3.4 and 1.2.3.4.5 and 2024.01.02.03\n'
  printf 'loopback 127.0.0.1 doc 192.0.2.7 any 0.0.0.0\n'
  printf 'iot prefix %s and placeholder local@domain.tld\n' "$m140"
  printf 'alias tester@localhost.localdomain and run aa:bb:cc:dd:ee:ff:11\n'
  printf 'bad date %s\n' "$febid"
  printf 'ssh git@github.com:org/repo.git, noreply@anthropic.com, a@example.com\n'
  printf 'zero mac 00:00:00:00:00:00 ipv6 fe80:0:0:0:1:2:3:4\n'
} >"$r/clean.md"
(cd "$r" && git add . && git commit -q -m clean-shapes)
out=$(run_hook "$r"); rc=$?
expect_eq "shape near-misses rc" "$rc" 0
expect_empty "shape near-misses output" "$out"

# SIG_SHAPES_OFF drops the named labels only.
r=$(newrepo shapes-off)
printf 'a %s b %s\n' "$mail" "$ip" >"$r/mix.md"
(cd "$r" && git add . && git commit -q -m mix)
out=$(printf '{"tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$r" | SIG_DENYLIST="$DENY" SIG_SHAPES_OFF="email" "$HOOK" 2>&1)
rc=$?
expect_eq "shapes-off rc" "$rc" 2
expect_contains "shapes-off keeps ipv4" "$out" "mix.md  ipv4"
expect_absent "shapes-off drops email" "$out" "mix.md  email"

# --- 15. repository-level ignore file ---------------------------------------
r=$(newrepo ignore-file)
printf 'email\n' >"$r/.sensitive-info-guard-ignore"
printf 'a %s b %s\n' "$mail" "$ip" >"$r/mix.md"
(cd "$r" && git add . && git commit -q -m mix)
out=$(run_hook "$r"); rc=$?
expect_eq "repo ignore rc" "$rc" 2
expect_contains "repo ignore keeps ipv4" "$out" "mix.md  ipv4"
expect_absent "repo ignore drops email" "$out" "mix.md  email"
expect_absent "repo ignore leaks nothing" "$out" "$mail"

r=$(newrepo ignore-all)
printf '# comment\nemail ipv4\n' >"$r/.sensitive-info-guard-ignore"
printf 'a %s b %s\n' "$mail" "$ip" >"$r/mix.md"
(cd "$r" && git add . && git commit -q -m mix)
out=$(run_hook "$r"); rc=$?
expect_eq "repo ignore all rc" "$rc" 0
expect_empty "repo ignore all output" "$out"

r=$(newrepo ignore-unknown)
printf 'bogus-label\n' >"$r/.sensitive-info-guard-ignore"
printf 'a %s b %s\n' "$mail" "$ip" >"$r/mix.md"
(cd "$r" && git add . && git commit -q -m mix)
out=$(run_hook "$r"); rc=$?
expect_eq "repo ignore unknown rc" "$rc" 2
expect_contains "repo ignore unknown keeps email" "$out" "mix.md  email"

# --- 16. merge commit and a filename with glob metacharacters ----------------
r=$(newrepo merge-scan)
(cd "$r" && git switch -q -c feature && printf 'x %s y\n' "$LITERAL" >"secret[1].txt" \
  && git add "secret[1].txt" && git commit -q -m feature \
  && git switch -q main && printf 'main change\n' >base.txt && git commit -q -am main \
  && git merge -q --no-ff feature -m merge)
out=$(run_hook "$r"); rc=$?
expect_eq "merge commit rc" "$rc" 2
expect_contains "merge literal filename" "$out" "secret[1].txt"
expect_absent "merge value not printed" "$out" "$LITERAL"

# --- 17. pushing another branch scans that branch, not the old upstream range --
r=$(newrepo push-other)
bare="${TOP}/origin-other.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
printf 'x %s y\n' "$LITERAL" >"$r/leak-main.md"
(cd "$r" && git add leak-main.md && git commit -q -m leak-main && git push -q 2>/dev/null)
out=$(run_hook "$r" "git push"); rc=$?
expect_eq "push-other baseline rc" "$rc" 2
expect_contains "push-other baseline names file" "$out" "leak-main.md"
(cd "$r" && git switch -q -c other HEAD~1 && printf 'clean\n' >clean-other.txt \
  && git add clean-other.txt && git commit -q -m clean-other && git switch -q main)
(cd "$r" && git push -q origin other 2>/dev/null)
out=$(run_hook "$r" "git push origin other"); rc=$?
expect_eq "push other clean rc" "$rc" 0
expect_empty "push other clean output" "$out"
(cd "$r" && git switch -q other && printf 'x %s y\n' "$LITERAL" >other-leak.txt \
  && git add other-leak.txt && git commit -q -m other-leak && git switch -q main)
(cd "$r" && git push -q origin other 2>/dev/null)
out=$(run_hook "$r" "git push origin other"); rc=$?
expect_eq "push other leak rc" "$rc" 2
expect_contains "push other leak names file" "$out" "other-leak.txt"
expect_absent "push other leak value not printed" "$out" "$LITERAL"

# --- 18. deleting a remote branch sends no commits ---------------------------
(cd "$r" && git push -q origin --delete other 2>/dev/null)
out=$(run_hook "$r" "git push origin --delete other"); rc=$?
expect_eq "push delete rc" "$rc" 0
expect_empty "push delete output" "$out"

# --- 19. multi-line command scans every push ---------------------------------
r=$(newrepo push-multiline)
bare="${TOP}/origin-multiline.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >multiline-leak.txt \
  && git add multiline-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null && git switch -q main)
out=$(run_hook "$r" 'git push origin main\ngit push origin other'); rc=$?
expect_eq "multiline push rc" "$rc" 2
expect_contains "multiline push names file" "$out" "multiline-leak.txt"

# --- 20. compound command scans every push, not just the last ----------------
r=$(newrepo push-compound)
bare="${TOP}/origin-compound.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >compound-leak.txt \
  && git add compound-leak.txt && git commit -q -m leak && git push -q origin other \
  && git switch -q main && printf 'clean\n' >clean-main.txt && git add clean-main.txt && git commit -q -m clean \
  && git push -q origin main 2>/dev/null)
out=$(run_hook "$r" "git push origin other && git push origin main"); rc=$?
expect_eq "compound push rc" "$rc" 2
expect_contains "compound push names file" "$out" "compound-leak.txt"

# --- 21. a new remote branch scans every commit, not only its tip ------------
r=$(newrepo push-newbranch)
bare="${TOP}/origin-newbranch.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c feature && printf 'x %s y\n' "$LITERAL" >newbranch-leak.txt \
  && git add newbranch-leak.txt && git commit -q -m leak && printf 'clean\n' >tip-clean.txt \
  && git add tip-clean.txt && git commit -q -m clean && git push -q origin feature 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin feature"); rc=$?
expect_eq "new branch push rc" "$rc" 2
expect_contains "new branch push names file" "$out" "newbranch-leak.txt"
expect_absent "new branch push value not printed" "$out" "$LITERAL"

# --- 22. deletion plus unresolved non-delete refspec is not skipped ----------
r=$(newrepo push-delete-plus-tag)
bare="${TOP}/origin-delete-plus-tag.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c old && printf 'clean\n' >old-clean.txt && git add old-clean.txt \
  && git commit -q -m clean && git push -q origin old && git switch -q -c tagged HEAD~1 \
  && printf 'x %s y\n' "$LITERAL" >tag-leak.txt && git add tag-leak.txt && git commit -q -m leak \
  && git tag v1 && git switch -q main)
out=$(run_hook "$r" "git push origin :old v1"); rc=$?
expect_eq "delete-plus-tag push rc" "$rc" 2
expect_contains "delete-plus-tag push names file" "$out" "tag-leak.txt"

# --- 23. two new refs at the same commit are both scanned --------------------
r=$(newrepo push-twin-refs)
bare="${TOP}/origin-twin-refs.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c twin1 && printf 'x %s y\n' "$LITERAL" >twin-leak.txt \
  && git add twin-leak.txt && git commit -q -m leak && git branch twin2 HEAD \
  && git push -q origin twin1 twin2 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin twin1 twin2"); rc=$?
expect_eq "twin new refs rc" "$rc" 2
expect_contains "twin new refs names file" "$out" "twin-leak.txt"

# --- 24. stacked new branches scan commits below the upper branch ------------
r=$(newrepo push-stack)
bare="${TOP}/origin-stack.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c stack1 && printf 'x %s y\n' "$LITERAL" >stack-leak.txt \
  && git add stack-leak.txt && git commit -q -m leak && git switch -q -c stack2 \
  && printf 'clean\n' >stack-clean.txt && git add stack-clean.txt && git commit -q -m clean \
  && git push -q origin stack1 stack2 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin stack1 stack2"); rc=$?
expect_eq "stacked new branches rc" "$rc" 2
expect_contains "stacked new branches names file" "$out" "stack-leak.txt"

# --- 25. redirection between arguments does not drop the refspec ------------
r=$(newrepo push-redirect)
bare="${TOP}/origin-redirect.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >redirect-leak.txt \
  && git add redirect-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin 2>/dev/null other"); rc=$?
expect_eq "redirected push rc" "$rc" 2
expect_contains "redirected push names file" "$out" "redirect-leak.txt"

# --- 26. an unparseable segment disables delete-only skip --------------------
r=$(newrepo push-parsefail)
bare="${TOP}/origin-parsefail.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && printf 'x %s y\n' "$LITERAL" >parse-leak.txt && git add parse-leak.txt && git commit -q -m leak)
out=$(run_hook "$r" "git push origin --delete main && echo 'unterminated"); rc=$?
expect_eq "parse failure fallback rc" "$rc" 2
expect_contains "parse failure fallback names file" "$out" "parse-leak.txt"

# --- 27. ANSI-C quoted refspec and @ destination are resolved ----------------
r=$(newrepo push-ansi)
bare="${TOP}/origin-ansi.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >ansi-leak.txt \
  && git add ansi-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin \$'\\\\x6fther'"); rc=$?
expect_eq "ansi-quoted refspec rc" "$rc" 2
expect_contains "ansi-quoted refspec names file" "$out" "ansi-leak.txt"

r=$(newrepo push-at)
bare="${TOP}/origin-at.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >at-leak.txt \
  && git add at-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null)
out=$(run_hook "$r" "git push origin @"); rc=$?
expect_eq "at refspec rc" "$rc" 2
expect_contains "at refspec names file" "$out" "at-leak.txt"

# --- 28. heredoc bodies are not parsed as commands ---------------------------
r=$(newrepo push-heredoc)
bare="${TOP}/origin-heredoc.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >heredoc-leak.txt \
  && git add heredoc-leak.txt && git commit -q -m leak && git push -q origin other \
  && git switch -q main)
out=$(run_hook "$r" "cat <<'EOF'\ngit push origin other\nEOF\ngit push origin main"); rc=$?
expect_eq "heredoc body ignored rc" "$rc" 0
expect_empty "heredoc body ignored output" "$out"
out=$(run_hook "$r" "cat <<'EOF'\nignored\nEOF\ngit push origin other"); rc=$?
expect_eq "heredoc post-command rc" "$rc" 2
expect_contains "heredoc post-command names file" "$out" "heredoc-leak.txt"
out=$(run_hook "$r" "cat <<-EOF\n\tbody\n\tEOF\ngit push origin other"); rc=$?
expect_eq "tab heredoc rc" "$rc" 2
expect_contains "tab heredoc names file" "$out" "heredoc-leak.txt"
out=$(run_hook "$r" "echo \$((1 << 2))\ngit push origin other"); rc=$?
expect_eq "arithmetic before push rc" "$rc" 2
expect_contains "arithmetic before push names file" "$out" "heredoc-leak.txt"
out=$(run_hook "$r" "bash <<'EOF'\ngit push origin other\nEOF"); rc=$?
expect_eq "shell heredoc body rc" "$rc" 2
expect_contains "shell heredoc body names file" "$out" "heredoc-leak.txt"
out=$(run_hook "$r" "cat <<'EOF';\ngit push origin other\nEOF"); rc=$?
expect_eq "separator before heredoc rc" "$rc" 0
expect_empty "separator before heredoc output" "$out"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
