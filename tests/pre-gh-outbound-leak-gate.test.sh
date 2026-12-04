#!/usr/bin/env bash
# Regression tests for hooks/pre-gh-outbound-leak-gate.sh.
# Run: bash pre-gh-outbound-leak-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/pre-gh-outbound-leak-gate.sh"

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/leakgate.XXXXXX")" || exit 1
trap 'rm -rf "$FIXTURE"' EXIT
cd "$FIXTURE" || exit 1

git init -q . 2>/dev/null || exit 1
: >.leak-guard

PATTERNS="$FIXTURE/leak-patterns"
printf '%s\n' '# private list' 'acmecorp' >"$PATTERNS"
export CLAUDE_LEAK_PATTERNS="$PATTERNS"

# Derived terms come from the real project list otherwise, which would make these
# suites depend on whatever the developer happens to have checked out.
PROJECTS="$FIXTURE/projects"
mkdir -p "$PROJECTS/-Users-x-Development-Contoso-widgetworks"
export CLAUDE_PROJECTS_DIR="$PROJECTS"

pass=0
fail=0

run_case() { # run_case <name> <expected-exit> <command-string>
  local name="$1" expected="$2" command="$3" got
  jq -n --arg cmd "$command" '{tool_input:{command:$cmd}}' | bash "$SUT" >/dev/null 2>&1
  got=$?
  if [ "$got" = "$expected" ]; then
    echo "PASS: $name (exit $got)"
    pass=$((pass + 1))
  else
    echo "FAIL: $name — expected exit $expected, got $got"
    fail=$((fail + 1))
  fi
}

printf '%s\n' 'Fixes ABC-1234 in the checkout flow.' >body-ticket.md
printf '%s\n' 'Sharpens an existing rule about controls.' >body-clean.md
printf '%s\n' 'Work delivered for AcmeCorp this week.' >body-client.md

run_case "ticket key in a body file is blocked" 2 \
  'gh pr create --base main --title "rules: x" --body-file body-ticket.md'

run_case "ticket key inline on the command line is blocked" 2 \
  'gh pr create --base main --title "XYZ-4321: fix the thing" --body "short"'

run_case "clean body passes" 0 \
  'gh pr create --base main --title "rules: x" --body-file body-clean.md'

run_case "private pattern in a body file is blocked" 2 \
  'gh pr create --base main --title "rules: x" --body-file body-client.md'

run_case "-F body=@file form is scanned" 2 \
  'gh api --method PATCH repos/o/r/pulls/1 -F body=@body-ticket.md'

run_case "issue comment is scanned" 2 \
  'gh issue comment 4 --body-file body-ticket.md'

run_case "a double-quoted body file path is scanned" 2 \
  'gh pr comment 4 --body-file "body-ticket.md"'

run_case "a single-quoted body file path is scanned" 2 \
  "gh pr comment 4 --body-file 'body-ticket.md'"

printf '%s\n' 'Fixes ABC-1234 in the checkout flow.' >'body with space.md'
run_case "a quoted body file path holding a space is scanned" 2 \
  'gh pr comment 4 --body-file "body with space.md"'

run_case "a quoted -F body=@file is scanned" 2 \
  'gh api --method PATCH repos/o/r/pulls/1 -F "body=@body-ticket.md"'

run_case "-F <file>, the short --body-file, is scanned" 2 \
  'gh pr create --base main --title "rules: x" -F body-ticket.md'

run_case "-F <file> on a comment is scanned" 2 \
  'gh pr comment 4 -F body-ticket.md'

run_case "release notes from -F <file> are scanned" 2 \
  'gh release create v1 -F body-ticket.md'

run_case "release notes from --notes-file are scanned" 2 \
  'gh release create v1 --notes-file body-ticket.md'

# A quoted string may be executed, so the trigger reads quoted spans too. Blanking
# them to silence `grep 'gh pr comment …'` let every form below publish unscanned.
run_case "a publish wrapped in bash -c is scanned" 2 \
  "bash -c 'gh pr comment 4 --body ABC-1234'"

run_case "a publish wrapped in sh -c with double quotes is scanned" 2 \
  'sh -c "gh pr comment 4 --body ABC-1234"'

run_case "a publish passed to eval is scanned" 2 \
  "eval 'gh pr comment 4 --body ABC-1234'"

# A search command matches its quoted pattern; it never runs it.
run_case "a gh subcommand in a grep pattern is not a publish" 0 \
  'git show HEAD:README.md | grep -c "gh api ABC-1234" || true
gh --version'
run_case "a gh subcommand in a single-quoted rg pattern is not a publish" 0 \
  "rg -n 'gh pr comment ABC-1234' notes.md"
run_case "a gh subcommand in a git grep pattern is not a publish" 0 \
  "git grep -n 'gh issue create ABC-1234'"
run_case "a publish after a grep on the same line is scanned" 2 \
  "grep -c 'gh api' notes.md && gh pr comment 4 --body ABC-1234"
run_case "a publish in a grep pattern's command substitution is scanned" 2 \
  'grep -c "$(gh pr comment 4 --body ABC-1234)" notes.md'
run_case "a publish wrapped in bash -c beside a grep is scanned" 2 \
  "grep -q x notes.md | bash -c 'gh pr comment 4 --body ABC-1234'"

run_case "a read command is not scanned" 0 \
  'gh pr view 87 --json body'

run_case "unrelated command is ignored" 0 \
  'git status'

SKIP_LEAK_GATE=1 run_case "bypass env var disables the gate" 0 \
  'gh pr create --base main --title "ABC-1 leak" --body "x"'

# The command may cd into the guarded repo from elsewhere; the payload's cwd is the
# session's, not that one. Missing this is a false ALLOW at exactly the moment the
# command is reaching into the repo being protected.
OUTSIDE="$(mktemp -d "${TMPDIR:-/tmp}/leakgate-outside.XXXXXX")"
(
  cd "$OUTSIDE" || exit 1
  git init -q . 2>/dev/null
  jq -n --arg cmd "cd $FIXTURE && gh pr create --base main --body-file body-ticket.md" \
    '{tool_input:{command:$cmd}}' | bash "$SUT" >/dev/null 2>&1
  [ $? -eq 2 ]
) && { echo "PASS: leading cd into the guarded repo is honoured (exit 2)"; pass=$((pass + 1)); } ||
  { echo "FAIL: leading cd into the guarded repo is honoured"; fail=$((fail + 1)); }
rm -rf "$OUTSIDE"

# The marker is what scopes this to repos meant to stay generic. Without it a
# client repo naming its own client in every PR body would be blocked, which is
# how a gate teaches its own bypass.
rm -f .leak-guard
run_case "no .leak-guard marker means the gate is inert" 0 \
  'gh pr create --base main --title "ABC-1234" --body-file body-ticket.md'
: >.leak-guard

# A missing private list must not fail open on the built-in class.
unset CLAUDE_LEAK_PATTERNS
export CLAUDE_LEAK_PATTERNS="$FIXTURE/does-not-exist"
run_case "built-in ticket class still fires with no private list" 2 \
  'gh pr create --base main --title "x" --body-file body-ticket.md'

# A body file under a project directory names that project in its path. If that
# counts as a leak, nothing can ever be published from the guarded repo.
run_case "a project name in a path argument is not a leak" 0 \
  "gh pr create --base main --title 'rules: x' --body-file /Users/x/Development/Contoso/widgetworks/body-clean.md"

# The guarded repo is in the project list too: a PR naming the repo itself, such as
# its own marketplace, must publish, while any other project's name stays blocked.
mkdir -p "$PROJECTS/-Users-x-Development-selfowner-selfrepo"
git remote add origin git@github.com:selfowner/selfrepo.git
run_case "the repo's own name in a PR title passes" 0 \
  'gh pr create --base main --title "chore: add the selfowner selfrepo marketplace" --body x'
run_case "another project's name still blocks in a repo with an origin" 2 \
  'gh pr create --base main --title "chore: port the widgetworks fix" --body x'

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
