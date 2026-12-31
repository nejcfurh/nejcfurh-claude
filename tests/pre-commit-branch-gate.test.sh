#!/usr/bin/env bash
# Regression tests for hooks/pre-commit-branch-gate.sh.
#
# Each case pipes a PreToolUse JSON payload into the hook from a throwaway
# repo and asserts on the exit code (0 = allowed, 2 = blocked). Covers the
# cross-repo cases: `git -C <path>` and `cd <path> &&` must gate on the
# TARGET repo's branch, not the cwd's. Run: bash pre-commit-branch-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# A failed mktemp must never leak this suite's git commands into the real repo.
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1
SUT="$SCRIPT_DIR/../hooks/pre-commit-branch-gate.sh"

pass=0
fail=0

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
unset CLAUDE_PROJECT_DIR

make_repo() { # make_repo <branch> -> prints repo path
  local r
  r=$(mktemp -d "${TMPDIR:-/tmp}/hooktest.XXXXXX")
  (cd "$r" && git init -q -b "$1" && git commit -q --allow-empty -m init)
  printf '%s\n' "$r"
}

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

main_repo=$(make_repo main)
master_repo=$(make_repo master)
feat_repo=$(make_repo feat/topic)

run_case "commit on main blocked" 2 "$main_repo" \
  'git commit -m "feat: x"'

run_case "commit on master blocked" 2 "$master_repo" \
  'git commit -m "feat: x"'

run_case "commit on feature branch allowed" 0 "$feat_repo" \
  'git commit -m "feat: x"'

run_case "non-commit command on main ignored" 0 "$main_repo" \
  'git status'

run_case "git -C feature repo allowed from main cwd" 0 "$main_repo" \
  "git -C $feat_repo commit -m \"feat: x\""

run_case "git -C quoted feature repo allowed from main cwd" 0 "$main_repo" \
  "git -C \"$feat_repo\" commit -m \"feat: x\""

# `R=<repo>; cd "$R" && git commit` is how a second repo is normally reached
# when the shell cwd resets between calls, and the unexpanded `$R` used to make
# the gate judge the SESSION repo's branch instead. It allowed a real commit
# onto main from a session sitting on a feature branch.
run_case "variable cd into a main repo blocked from feature cwd" 2 "$feat_repo" \
  "R=$main_repo; cd \"\$R\" && git commit -m \"feat: x\""

run_case "variable -C into a main repo blocked from feature cwd" 2 "$feat_repo" \
  "R=$main_repo; git -C \"\$R\" commit -m \"feat: x\""

run_case "variable cd into a feature repo still allowed from main cwd" 0 "$main_repo" \
  "R=$feat_repo; cd \"\$R\" && git commit -m \"feat: x\""

# A variable the command does not assign stays unresolvable, so the gate keeps
# judging the cwd repo rather than inventing a target.
run_case "unassigned variable cd falls back to the cwd repo" 2 "$main_repo" \
  'cd "$SOMEWHERE_ELSE" && git commit -m "feat: x"'

run_case "git -C main repo blocked from feature cwd" 2 "$feat_repo" \
  "git -C $main_repo commit -m \"feat: x\""

run_case "cd feature repo allowed from main cwd" 0 "$main_repo" \
  "cd $feat_repo && git commit -m \"feat: x\""

run_case "cd main repo blocked from feature cwd" 2 "$feat_repo" \
  "cd $main_repo && git commit -m \"feat: x\""

# Compound commands that switch branches BEFORE committing must be judged by
# the branch the commit will actually land on, not the pre-execution branch.
run_case "checkout -b then commit allowed from main cwd" 0 "$main_repo" \
  'git checkout -b feat/new-thing && git commit -m "feat: x"'

run_case "switch -c then commit allowed from main cwd" 0 "$main_repo" \
  'git switch -c feat/new-thing && git commit -m "feat: x"'

run_case "checkout main then commit blocked from feature cwd" 2 "$feat_repo" \
  'git checkout main && git commit -m "feat: x"'

run_case "checkout -b main then commit still blocked" 2 "$feat_repo" \
  'git checkout -b main && git commit -m "feat: x"'

# -B / -C force-create and check out exactly as -b / -c do. Listing only the
# lowercase forms made `awk '{print $NF}'` yield the flag itself, which the
# `-*)` arm discarded — leaving the safe current branch as the prediction.
run_case "checkout -B main then commit blocked" 2 "$feat_repo" \
  'git checkout -B main && git commit -m "feat: x"'

run_case "switch -C main then commit blocked" 2 "$feat_repo" \
  'git switch -C main && git commit -m "feat: x"'

run_case "checkout -B feature then commit allowed" 0 "$main_repo" \
  'git checkout -B feat/new-thing && git commit -m "feat: x"'

# Git-level options sit between `git` and the subcommand, so the literal
# substring "git commit" this gate used to fall back to matched none of these.
run_case "--no-pager commit on main blocked" 2 "$main_repo" \
  'git --no-pager commit -m "feat: x"'

run_case "double-space commit on main blocked" 2 "$main_repo" \
  'git  commit -m "feat: x"'

run_case "-c config commit on main blocked" 2 "$main_repo" \
  'git -c core.pager=cat commit -m "feat: x"'

run_case "--git-dir commit on main blocked" 2 "$main_repo" \
  'git --git-dir=.git --work-tree=. commit -m "feat: x"'

# The same words inside a quoted argument are data, not a commit — this gate
# must not block a command that merely mentions one.
run_case "quoted commit words are not a commit" 0 "$main_repo" \
  "grep -n 'git commit' hooks/pre-commit-branch-gate.sh"

# Shell grouping must not hide the command word. These forms bypassed the gate
# when ( ) { } were treated as ordinary characters.
run_case "subshell commit on main blocked" 2 "$main_repo" \
  '(git commit -m "feat: x")'

run_case "subshell no-arg commit on main blocked" 2 "$main_repo" \
  '(git commit)'

run_case "command-substituted commit on main blocked" 2 "$main_repo" \
  'out=$(git commit -m "feat: x")'

run_case "brace-group commit on main blocked" 2 "$main_repo" \
  '{ git commit -m "feat: x"; }'

# A `cd` anywhere before the commit names the target repo, not just a leading one.
run_case "subshell cd to feature repo allowed" 0 "$main_repo" \
  "(cd $feat_repo && git commit -m \"feat: x\")"

run_case "subshell cd to main repo blocked" 2 "$feat_repo" \
  "(cd $main_repo && git commit -m \"feat: x\")"

run_case "cd after another command still resolves" 0 "$main_repo" \
  "true && cd $feat_repo && git commit -m \"feat: x\""

# ...but it must stop applying once the group closes, or the later commit would
# be judged against the wrong repo and let through.
run_case "cd scoped to its subshell, later commit still gated" 2 "$main_repo" \
  "(cd $feat_repo && git status); git commit -m \"feat: x\""

# A default branch named neither main nor master is read from origin/HEAD.
dev_repo=$(make_repo develop)
(cd "$dev_repo" && git update-ref refs/remotes/origin/develop HEAD \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop)
run_case "commit on a develop default blocked" 2 "$dev_repo" \
  'git commit -m "feat: x"'

run_case "checkout develop default then commit blocked" 2 "$feat_repo" \
  "cd $dev_repo && git checkout develop && git commit -m \"feat: x\""

run_case "checkout -b feature in a develop-default repo allowed" 0 "$dev_repo" \
  'git checkout -b feat/new-thing && git commit -m "feat: x"'

# A develop branch that is not the default stays an ordinary branch.
nondefault_repo=$(make_repo develop)
(cd "$nondefault_repo" && git update-ref refs/remotes/origin/main HEAD \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main)
run_case "commit on a non-default develop allowed" 0 "$nondefault_repo" \
  'git commit -m "feat: x"'

run_case "commit on main in a quoted substitution blocked" 2 "$main_repo" \
  'out="$(git commit -m "feat: x" 2>&1)"'
run_case "commit on a feature branch in a quoted substitution allowed" 0 "$feat_repo" \
  'out="$(git commit -m "feat: x" 2>&1)"'

# Bypass env var must allow anything through.
jq -n --arg cmd 'git commit -m "x"' '{tool_input:{command:$cmd}}' \
  | (cd "$main_repo" && SKIP_COMMIT_BRANCH_GATE=1 bash "$SUT") >/dev/null 2>&1
if [ $? -eq 0 ]; then
  echo "PASS: bypass env allows commit on main (exit 0)"
  pass=$((pass + 1))
else
  echo "FAIL: bypass env allows commit on main — expected exit 0"
  fail=$((fail + 1))
fi

rm -rf "$main_repo" "$master_repo" "$feat_repo" "$dev_repo" "$nondefault_repo"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
