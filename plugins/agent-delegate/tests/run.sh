#!/bin/zsh
# agent-delegate tests: run every tests/cases/*.sh against fake qoderclicn,
# dsh, doubao, codebuddy and opencode stubs. No network, no real agent CLIs, no Credits spent.
set -u

HERE="${0:A:h}"
counts="$(mktemp "${TMPDIR:-/tmp}/agent-delegate-tests.XXXXXX")" || exit 1
trap 'rm -f "$counts"' EXIT

cases=("$HERE"/cases/*.sh(N))
if (( ${#cases} == 0 )); then
  print -u2 -- "no test cases found under $HERE/cases"
  print -- "0 passed, 0 failed"
  exit 1
fi

overall=0
broken=0
for test_file in "${cases[@]}"; do
  before="$(wc -l < "$counts" | tr -d ' ')"
  AGENT_DELEGATE_TEST_COUNTS="$counts" zsh "$test_file"
  rc=$?
  after="$(wc -l < "$counts" | tr -d ' ')"
  if (( after == before )); then
    print -u2 -- "FAIL: ${test_file:t}: exited $rc without reporting counts"
    broken=$((broken + 1))
    overall=1
  elif (( rc != 0 )); then
    overall=1
  fi
done

pass=0
fail=0
while read -r p f; do
  pass=$((pass + p))
  fail=$((fail + f))
done < "$counts"
fail=$((fail + broken))
print -- "$pass passed, $fail failed"
(( overall == 0 && fail == 0 ))
