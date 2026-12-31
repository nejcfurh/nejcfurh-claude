#!/usr/bin/env bash
# Regression tests for hooks/pre-gh-inline-body-gate.sh — refuses a multi-line
# PR, issue or comment body passed inline with --body/-b.
#
# The quiet cases matter as much as the blocking ones: a single-line body, a body
# file, a multi-line command whose body is one line, and text that only mentions
# `gh pr create` must all pass, or the gate taxes every PR command.
# Run: bash pre-gh-inline-body-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/pre-gh-inline-body-gate.sh"

pass=0
fail=0

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq is required to build payloads"; exit 0; }
command -v perl >/dev/null 2>&1 || { echo "SKIP: perl is required by the gate"; exit 0; }

run() { jq -n --arg cmd "$1" '{tool_input:{command:$cmd}}' | bash "$SUT" 2>&1; }

blocks() {
  local name="$1" out rc
  out=$(run "$2")
  rc=$?
  if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q -- '--body-file'; then
    echo "PASS: blocks — $name"; pass=$((pass + 1))
  else
    echo "FAIL: blocks — $name (rc=$rc)"; fail=$((fail + 1))
  fi
}

quiet() {
  local name="$1" out rc
  out=$(run "$2")
  rc=$?
  if [ "$rc" = 0 ] && [ -z "$out" ]; then
    echo "PASS: quiet — $name"; pass=$((pass + 1))
  else
    echo "FAIL: quiet — $name (rc=$rc, output: ${out:-none})"; fail=$((fail + 1))
  fi
}

nl=$'\n'

# --- blocks: a multi-line body passed inline ----------------------------------
blocks "pr create, quoted body spans lines" "gh pr create --title t --body \"## Summary${nl}- one${nl}- two\""
blocks "pr create, -b short flag" "gh pr create -t t -b \"line one${nl}line two\""
blocks "pr create, --body= form" "gh pr create --title t --body=\"a${nl}b\""
blocks "single-quoted body" "gh pr create --title t --body 'a${nl}b'"
blocks "heredoc in substitution" "gh pr create --title t --body \"\$(cat <<'EOF'${nl}## Summary${nl}- x (see y${nl}EOF${nl})\""
blocks "unquoted heredoc substitution" "gh pr create --title t --body \$(cat <<EOF${nl}x${nl}EOF${nl})"
blocks "pr comment" "gh pr comment 12 --body \"a${nl}b\""
blocks "pr edit" "gh pr edit 12 --body \"a${nl}b\""
blocks "issue create" "gh issue create --title t --body \"a${nl}b\""
blocks "issue comment" "gh issue comment 3 -b \"a${nl}b\""
blocks "pr review" "gh pr review 12 --comment -b \"a${nl}b\""
blocks "after cd" "cd /tmp/repo && gh pr create --title t --body \"a${nl}b\""
blocks "body with escaped quote" "gh pr create --title t --body \"say \\\"hi\\\"${nl}b\""

blocks "quoted subcommand" "gh pr \"comment\" 12 --body \"a${nl}b\""
blocks "in a double-quoted substitution" "url=\"\$(gh pr create --title t --body 'a${nl}b')\""

# --- quiet ---------------------------------------------------------------------
quiet "single-line body" 'gh pr create --title t --body "one line"'
quiet "body file" 'gh pr create --title t --body-file /tmp/body.md'
quiet "body file, = form" 'gh pr create --title t --body-file=/tmp/body.md'
quiet "single-line substitution" 'gh pr create --title t --body "$(cat /tmp/body.md)"'
quiet "multi-line command, one-line body" "gh pr create --title t --body \"one\" &&${nl}gh pr view"
quiet "no body at all" 'gh pr create --fill'
quiet "pr view" 'gh pr view 12 --json body'
quiet "mention inside a commit message" "git commit -m \"docs: explain gh pr create --body${nl}${nl}more\""
quiet "mention inside a heredoc to a file" "cat >/tmp/x.md <<'EOF'${nl}gh pr create --body \"a${nl}b\"${nl}EOF"
quiet "-b belongs to git checkout" "git checkout -b x &&${nl}gh pr create --title t --body-file /tmp/b.md"
quiet "-B base flag, not body" "gh pr create -B main --title t --body-file /tmp/b.md${nl}echo done"
out=$(jq -n --arg cmd "gh pr create --title t --body \"a${nl}b\"" '{tool_input:{command:$cmd}}' \
  | SKIP_GH_INLINE_BODY_GATE=1 bash "$SUT" 2>&1)
rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then echo "PASS: bypass"; pass=$((pass + 1)); else echo "FAIL: bypass (rc=$rc)"; fail=$((fail + 1)); fi

# --- the dispatcher routes to the gate -----------------------------------------
out=$(jq -n --arg cmd "gh pr create --title t --body \"a${nl}b\"" '{tool_input:{command:$cmd}}' \
  | bash "$SCRIPT_DIR/../hooks/gh-gate-dispatch.sh" 2>&1)
rc=$?
if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'multi-line body'; then
  echo "PASS: gh-gate-dispatch routes pr create to the gate"; pass=$((pass + 1))
else
  echo "FAIL: gh-gate-dispatch did not block (rc=$rc)"; fail=$((fail + 1))
fi

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
