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

# --- 29. git -C <other> push scans the pushed repository, not cwd -----------
r=$(newrepo push-cwd-clean)
other=$(newrepo push-cross-repo)
bare="${TOP}/origin-cross.git"
git init -q --bare "$bare"
(cd "$other" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
branch=$(cd "$other" && git symbolic-ref --short HEAD)
(cd "$other" && printf 'x %s y\n' "$LITERAL" >cross-leak.txt && git add cross-leak.txt \
  && git commit -q -m cross-leak && git push -q origin HEAD 2>/dev/null)
out=$(run_hook "$r" "git -C $other push origin $branch"); rc=$?
expect_eq "cross-repo explicit push rc" "$rc" 2
expect_contains "cross-repo explicit push names file" "$out" "cross-leak.txt"
out=$(run_hook "$r" "git -C $other push"); rc=$?
expect_eq "cross-repo bare push rc" "$rc" 2
expect_contains "cross-repo bare push names file" "$out" "cross-leak.txt"
plain2="${TOP}/plain-outside"
mkdir -p "$plain2"
out=$(run_hook "$plain2" "git -C $other push origin $branch"); rc=$?
expect_eq "cross-repo push from outside rc" "$rc" 2
expect_contains "cross-repo push from outside names file" "$out" "cross-leak.txt"

# --- 30. shell wrappers and unsupported push options fall back safely -------
r=$(newrepo push-wrapper)
bare="${TOP}/origin-wrapper.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >wrapper-leak.txt \
  && git add wrapper-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin --delete old && { git push origin other; }"); rc=$?
expect_eq "braced push after delete rc" "$rc" 2
expect_contains "braced push after delete names file" "$out" "wrapper-leak.txt"
out=$(run_hook "$r" "if true; then git push origin other; fi"); rc=$?
expect_eq "then-wrapped push rc" "$rc" 2
expect_contains "then-wrapped push names file" "$out" "wrapper-leak.txt"
out=$(run_hook "$r" "env git push origin other"); rc=$?
expect_eq "env-wrapped push rc" "$rc" 2
expect_contains "env-wrapped push names file" "$out" "wrapper-leak.txt"
out=$(cd "$r" && SIG_CMD="git push origin --delete old --tags" python3 -I "$HERE/../scripts/push_targets.py" 2>/dev/null)
expect_contains "unsupported push option falls back" "$out" "fallback"
expect_absent "unsupported push option is not skipped" "$out" "skip"

# --- 31. push target ranges contain resolved object IDs only -----------------
r=$(newrepo push-oid)
out=$(cd "$r" && SIG_CMD="git push /nonexistent/repo HEAD" python3 -I "$HERE/../scripts/push_targets.py" 2>/dev/null)
range_val=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "range" { print $3; exit }')
if [[ $range_val =~ ^[0-9a-f]{40}\.\.[0-9a-f]{40}$ ]]; then
  ok
else
  bad "push targets resolved range: got [$range_val]"
fi
inj="${TOP}/sig-inj"
out=$(cd "$r" && SIG_CMD="git push /nonexistent/repo \$'HEAD\\nrange\\t--output=${inj}'" python3 -I "$HERE/../scripts/push_targets.py" 2>/dev/null)
expect_absent "newline refspec does not inject a range line" "$out" "--output"
if [ -e "$inj" ]; then bad "newline refspec wrote injection file"; else ok; fi

# --- 32. --follow-tags and --tags still scan explicit and enumerated refs ----
r=$(newrepo push-follow-tags)
bare="${TOP}/origin-follow-tags.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >follow-leak.txt \
  && git add follow-leak.txt && git commit -q -m leak && git tag -a v-follow -m tag)
(cd "$r" && git push -q origin other --follow-tags 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin other --follow-tags"); rc=$?
expect_eq "follow-tags non-current branch rc" "$rc" 2
expect_contains "follow-tags non-current branch names file" "$out" "follow-leak.txt"

r=$(newrepo push-tags-only)
bare="${TOP}/origin-tags-only.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >tags-only-leak.txt \
  && git add tags-only-leak.txt && git commit -q -m leak && git tag v-tag-leak)
(cd "$r" && git push -q origin v-tag-leak 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin --tags"); rc=$?
expect_eq "tags-only push rc" "$rc" 2
expect_contains "tags-only push names file" "$out" "tags-only-leak.txt"

# --- 33. each repository keeps its own ignore policy in a multi-repo push ---
clean=$(newrepo push-policy-cwd)
a=$(newrepo push-policy-a)
b=$(newrepo push-policy-b)
bare_a="${TOP}/origin-policy-a.git"
bare_b="${TOP}/origin-policy-b.git"
git init -q --bare "$bare_a"
git init -q --bare "$bare_b"
(cd "$a" && git remote add origin "$bare_a" && git push -q -u origin HEAD 2>/dev/null)
(cd "$b" && git remote add origin "$bare_b" && git push -q -u origin HEAD 2>/dev/null)
(cd "$a" && printf 'email\n' >.sensitive-info-guard-ignore \
  && printf 'contact %s\n' "$mail" >leakA.md && git add .sensitive-info-guard-ignore leakA.md \
  && git commit -q -m leak-a && git push -q origin HEAD 2>/dev/null)
(cd "$b" && printf 'contact %s\n' "$mail" >leakB.md \
  && printf 'x %s y\n' "$LITERAL" >secretB.md && git add leakB.md secretB.md \
  && git commit -q -m leak-b && git push -q origin HEAD 2>/dev/null)
branch_a=$(cd "$a" && git symbolic-ref --short HEAD)
branch_b=$(cd "$b" && git symbolic-ref --short HEAD)
top_b=$(cd "$b" && git rev-parse --show-toplevel)
out=$(run_hook "$clean" "git -C $a push origin $branch_a && git -C $b push origin $branch_b"); rc=$?
expect_eq "multi-repo policy rc" "$rc" 2
expect_contains "multi-repo shape uses repo policy" "$out" "$top_b/leakB.md  email"
expect_contains "multi-repo literal paths prefixed" "$out" "$top_b/secretB.md  own-login"
expect_absent "multi-repo ignored repo not reported" "$out" "leakA.md"

# --- 34. --all derives each branch's remote-tracking baseline ----------------
r=$(newrepo push-all-branches)
bare="${TOP}/origin-all.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >all-leak.txt \
  && git add all-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push origin --all"); rc=$?
expect_eq "all-branches push rc" "$rc" 2
expect_contains "all-branches push names file" "$out" "all-leak.txt"

# --- 35. bare --follow-tags does not scan old tag history as a new tree ------
r=$(newrepo push-follow-many)
bare="${TOP}/origin-follow-many.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && for i in $(seq 1 201); do printf 'item %s\n' "$i" >"many-$i.txt"; done \
  && git add . && git commit -q -m many && git tag -a v-base -m base \
  && git push -q origin HEAD --follow-tags 2>/dev/null)
(cd "$r" && printf 'x %s y\n' "$LITERAL" >follow-many-leak.txt && git add follow-many-leak.txt \
  && git commit -q -m leak && git push -q origin HEAD --follow-tags 2>/dev/null)
out=$(run_hook "$r" "git push --follow-tags"); rc=$?
expect_eq "bare follow-tags many files rc" "$rc" 2
expect_contains "bare follow-tags many files names file" "$out" "follow-many-leak.txt"
expect_absent "bare follow-tags many files not truncated" "$out" "truncated"

# --- 36. truncation at the file cap is reported ------------------------------
r=$(newrepo file-cap)
(cd "$r" && for i in $(seq 1 201); do printf 'item %s\n' "$i" >"cap-$i.txt"; done \
  && git add . && git commit -q -m many)
out=$(run_hook "$r"); rc=$?
expect_eq "file cap clean rc" "$rc" 0
expect_contains "file cap warning" "$out" "truncated at 200"

# --- 37. --repo supplies the destination when no remote is positional --------
r=$(newrepo push-repo-opt)
bare="${TOP}/origin-repo-opt.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && git push -q -u origin HEAD 2>/dev/null)
(cd "$r" && git switch -q -c other && printf 'x %s y\n' "$LITERAL" >repo-opt-leak.txt \
  && git add repo-opt-leak.txt && git commit -q -m leak && git push -q origin other 2>/dev/null && git switch -q main)
out=$(run_hook "$r" "git push --repo=ignored origin other"); rc=$?
expect_eq "--repo= ignored push rc" "$rc" 2
expect_contains "--repo= ignored push names file" "$out" "repo-opt-leak.txt"
rng=$(cd "$r" && SIG_CMD="git push --repo=ignored origin other" python3 -I "$HERE/../scripts/push_targets.py" 2>/dev/null |
  awk -F'\t' '$1 == "range" { print $3; exit }')
case "$rng" in
  4b825dc642cb6eb9a060e54bf8d69288fbee4904..*) bad "--repo= ignored treated origin as destination: got empty-tree range [$rng]" ;;
  *) ok ;;
esac
out=$(run_hook "$r" "git push --repo ignored origin other"); rc=$?
expect_eq "--repo ignored push rc" "$rc" 2
expect_contains "--repo ignored push names file" "$out" "repo-opt-leak.txt"

# --- 38. an unconfigured --repo still enumerates refs for fallback scan ------
r=$(newrepo push-repo-unconfigured)
(cd "$r" && printf 'x %s y\n' "$LITERAL" >repo-tag-leak.txt && git add repo-tag-leak.txt \
  && git commit -q -m leak && git tag v-repo-leak)
out=$(cd "$r" && SIG_CMD="git push --repo /nonexistent/x.git --tags" python3 -I "$HERE/../scripts/push_targets.py" 2>/dev/null)
expect_contains "unconfigured --repo enumerates tags" "$out" "enum	"

# --- 39. enumerated target cap is reported instead of silent truncation ------
r=$(newrepo push-enum-cap)
bare="${TOP}/origin-enum-cap.git"
git init -q --bare "$bare"
(cd "$r" && git remote add origin "$bare" && for i in $(seq 1 51); do git branch "b$i"; done)
out=$(run_hook "$r" "git push origin --all"); rc=$?
expect_eq "enumerated cap rc" "$rc" 2
expect_contains "enumerated cap report" "$out" "Not all pushed refs were scanned"

r=$(newrepo push-enum-empty)
(cd "$r" && git checkout -q --orphan blank && git rm -rqf . && git commit -q --allow-empty -m blank \
  && git branch -D main -q && for i in $(seq 1 51); do git branch "e$i"; done)
out=$(run_hook "$r" "git push --repo /nonexistent/x.git --all"); rc=$?
expect_eq "enumerated cap empty scan rc" "$rc" 2
expect_contains "enumerated cap empty scan report" "$out" "Not all pushed refs were scanned"

r=$(newrepo push-enum-time)
(cd "$r" && for i in $(seq 1 12); do git branch "t$i"; done)
out=$(cd "$r" && SIG_CMD="git push --repo /nonexistent/x.git --all" SIG_ENUM_TIME_BUDGET=0 \
  python3 -I "$HERE/../scripts/push_targets.py" 2>/dev/null)
expect_contains "enumerated time budget reports incomplete" "$out" "incomplete	time"
