#!/usr/bin/env bash
# Regression tests for hooks/pre-push-verify-gate.sh.
#
# Each case pipes a PreToolUse JSON payload into the hook from a throwaway
# repo and asserts on the exit code (0 = allowed, 2 = blocked). The marker
# .git/verify-done-ok is what /verify-done writes on a READY verdict.
# Run: bash pre-push-verify-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# A failed mktemp must never leak this suite's git commands into the real repo.
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1
SUT="$SCRIPT_DIR/../hooks/pre-push-verify-gate.sh"

pass=0
fail=0

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
unset CLAUDE_PROJECT_DIR

make_repo() { # -> prints repo path
  local r
  r=$(mktemp -d "${TMPDIR:-/tmp}/hooktest.XXXXXX")
  (cd "$r" && git init -q -b feat/topic && git commit -q --allow-empty -m init)
  printf '%s\n' "$r"
}

# The marker's first line is the verified HEAD — the gate trusts it only while
# HEAD still matches. /verify-done writes it with `git rev-parse HEAD`.
write_marker() { git -C "$1" rev-parse HEAD > "$1/.git/verify-done-ok"; }

run_case() { # run_case <name> <expected-exit> <cwd> <command-string>
  local name="$1" expected="$2" cwd="$3" command="$4" got
  jq -n --arg cmd "$command" '{tool_input:{command:$cmd}}' \
    | (cd "$cwd" && bash "$SUT") >/dev/null 2>&1
  got=$?
  if [ "$got" = "$expected" ]; then
    echo "PASS: $name (exit $got)"
    pass=$((pass + 1))
  else
    echo "FAIL: $name — expected exit $expected, got $got"
    fail=$((fail + 1))
  fi
}

bare=$(make_repo)
run_case "push without marker blocked" 2 "$bare" 'git push origin feat/topic'

fresh=$(make_repo)
write_marker "$fresh"
run_case "push with fresh marker allowed" 0 "$fresh" 'git push origin feat/topic'

# A marker recorded for an earlier commit must not certify a later one: verify,
# then move HEAD, and the mtime-fresh marker no longer matches.
moved=$(make_repo)
write_marker "$moved"
(cd "$moved" && git commit -q --allow-empty -m second)
run_case "marker for an earlier commit blocked" 2 "$moved" 'git push origin feat/topic'

# A date-only marker (the pre-HEAD-binding format) carries no SHA — never trusted.
legacy=$(make_repo)
date > "$legacy/.git/verify-done-ok"
run_case "legacy date-only marker blocked" 2 "$legacy" 'git push origin feat/topic'

stale=$(make_repo)
write_marker "$stale"
touch -t 202601010000 "$stale/.git/verify-done-ok"
run_case "push with stale marker blocked" 2 "$stale" 'git push origin feat/topic'

run_case "deletion push exempt" 0 "$bare" 'git push origin --delete feat/old'
run_case "tag push exempt" 0 "$bare" 'git push origin --tags'
run_case "colon delete refspec exempt" 0 "$bare" 'git push origin :feat/old'
run_case "mixed delete and branch push blocked" 2 "$bare" \
  'git push origin feat/topic :feat/old'
run_case "delete flag on continuation line exempt" 0 "$bare" 'git push origin \
  --delete feat/old'
run_case "non-push command ignored" 0 "$bare" 'git status'

# The false positive that blocked this fix's own release commit: `git push`
# quoted inside a commit message must not put the commit through push gates.
run_case "commit message mentioning git push not gated" 0 "$bare" \
  'git commit -m "docs: exempt the git push origin :dead form, but only sometimes"'

run_case "git -C fresh repo allowed from bare cwd" 0 "$bare" \
  "git -C $fresh push origin feat/topic"
run_case "git -C bare repo blocked from fresh cwd" 2 "$fresh" \
  "git -C $bare push origin feat/topic"

# Any git-level option before `push` used to make the detection regex miss and
# the gate exit 0 — an unverified push of real code.
run_case "--no-pager push without marker blocked" 2 "$bare" \
  'git --no-pager push origin feat/topic'
run_case "--git-dir push without marker blocked" 2 "$bare" \
  'git --git-dir=.git --work-tree=. push origin feat/topic'
run_case "double-space push without marker blocked" 2 "$bare" \
  'git  push origin feat/topic'

# --follow-tags pushes the current branch as well as tags, so it is NOT a
# tag-only push and must still require a marker.
run_case "--follow-tags push without marker blocked" 2 "$bare" \
  'git push --follow-tags'
run_case "--follow-tags with remote blocked" 2 "$bare" \
  'git push --follow-tags origin'

# --tags is only exempt when nothing else is being pushed alongside it.
run_case "--tags with a branch refspec blocked" 2 "$bare" \
  'git push --tags origin feat/topic'

# The marker certifies ONE commit. Pushing a ref that does not point at it must
# not be waved through just because HEAD happens to match the marker.
otherref=$(make_repo)
write_marker "$otherref"
git -C "$otherref" branch other
git -C "$otherref" commit -q --allow-empty -m "unverified work"
git -C "$otherref" branch -f other HEAD
git -C "$otherref" checkout -q feat/topic
git -C "$otherref" reset -q --hard HEAD~1     # HEAD back to the marked commit
run_case "push of an unmarked branch blocked" 2 "$otherref" 'git push origin other'
run_case "explicit refspec of an unmarked branch blocked" 2 "$otherref" \
  'git push origin other:other'
run_case "push of the marked branch still allowed" 0 "$otherref" 'git push origin feat/topic'
run_case "--all with an unmarked branch blocked" 2 "$otherref" 'git push --all origin'

# An exemption on one invocation must not cover the whole command line.
run_case "exempt tag push then real push blocked" 2 "$bare" \
  'git push origin --tags && git push origin feat/topic'
run_case "delete push then real push blocked" 2 "$bare" \
  'git push origin --delete feat/old && git push origin feat/topic'
run_case "two exempt pushes stay exempt" 0 "$bare" \
  'git push origin --tags && git push origin :feat/old'

# TTL override: a marker older than a tiny TTL is stale.
jq -n --arg cmd 'git push origin feat/topic' '{tool_input:{command:$cmd}}' \
  | (cd "$stale" && VERIFY_DONE_TTL_MINUTES=1 bash "$SUT") >/dev/null 2>&1
if [ $? -eq 2 ]; then
  echo "PASS: TTL override respected (exit 2)"
  pass=$((pass + 1))
else
  echo "FAIL: TTL override respected — expected exit 2"
  fail=$((fail + 1))
fi

run_case "push without marker in a quoted substitution blocked" 2 "$bare" \
  'out="$(git push origin feat/topic 2>&1)"'
run_case "push with fresh marker in a quoted substitution allowed" 0 "$fresh" \
  'out="$(git push origin feat/topic 2>&1)"'

run_case "tag push with a redirection exempt" 0 "$bare" 'git push origin --tags 2>&1'
run_case "push with a redirection and no marker blocked" 2 "$bare" 'git push origin feat/topic 2>&1'

# Bypass env var must allow anything through.
jq -n --arg cmd 'git push origin feat/topic' '{tool_input:{command:$cmd}}' \
  | (cd "$bare" && SKIP_VERIFY_GATE=1 bash "$SUT") >/dev/null 2>&1
if [ $? -eq 0 ]; then
  echo "PASS: bypass env allows push (exit 0)"
  pass=$((pass + 1))
else
  echo "FAIL: bypass env allows push — expected exit 0"
  fail=$((fail + 1))
fi

rm -rf "$bare" "$fresh" "$moved" "$legacy" "$stale"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
