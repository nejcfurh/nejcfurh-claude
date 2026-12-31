#!/usr/bin/env bash
# Regression tests for hooks/pre-merge-gate.sh.
#
# Each case pipes a PreToolUse JSON payload into the hook and asserts on the
# exit code (0 = allowed, 2 = blocked). Run: bash pre-merge-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# A failed mktemp must never leak this suite's git commands into the real repo.
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1
SUT="$SCRIPT_DIR/../hooks/pre-merge-gate.sh"

pass=0
fail=0

run_case() { # run_case <name> <expected-exit> <command-string>
  local name="$1" expected="$2" command="$3" got
  jq -n --arg cmd "$command" '{tool_input:{command:$cmd}}' \
    | bash "$SUT" >/dev/null 2>&1
  got=$?
  if [ "$got" = "$expected" ]; then
    echo "PASS: $name (exit $got)"
    pass=$((pass + 1))
  else
    echo "FAIL: $name — expected exit $expected, got $got"
    fail=$((fail + 1))
  fi
}

run_case "gh pr merge blocked" 2 \
  'gh pr merge 123 --squash'

run_case "merge buried in compound command blocked" 2 \
  'git push origin feat/x && gh pr merge 123 --squash --delete-branch'

run_case "gh api merge endpoint blocked" 2 \
  'gh api repos/owner/repo/pulls/5/merge -X PUT'

# A here-string is not a heredoc opener. Read as one, it dropped every later
# line from the scan, the merge included.
run_case "merge on the line after a here-string blocked" 2 \
  'grep x <<<WORD
gh pr merge 123'

run_case "gh pr view allowed" 0 \
  'gh pr view 123'

run_case "gh pr create allowed" 0 \
  'gh pr create --title "feat: x" --body "y"'

run_case "gh api pulls read allowed" 0 \
  'gh api repos/owner/repo/pulls/5'

run_case "unrelated merge word allowed" 0 \
  'git merge --no-ff feat/x'

run_case "merge text quoted in PR body allowed" 0 \
  'gh pr create --title "feat: x" --body "the gate blocks gh pr merge and gh api pulls/5/merge"'

run_case "merge text in multi-line commit body allowed" 0 \
  'git commit -m "docs: x

explain that gh pr merge is blocked"'

run_case "real merge after quoted prose still blocked" 2 \
  'echo "gh pr merge is fine to mention" && gh pr merge 123'

run_case "merge text in heredoc body allowed" 0 \
  'cat > body.md << '"'"'EOF'"'"'
the gate blocks gh pr merge and gh api pulls/5/merge
EOF
gh api -X PATCH repos/o/r/pulls/2 -F body=@body.md'

run_case "real merge after heredoc still blocked" 2 \
  'cat > body.md << EOF
prose about merging
EOF
gh pr merge 123'

# The path is an argument, not prose: quoting all or part of it hides nothing.
run_case "gh api merge path in double quotes blocked" 2 \
  'gh api "repos/o/r/pulls/1/merge" -X PUT'

run_case "gh api merge path in single quotes blocked" 2 \
  "gh api -X PUT 'repos/o/r/pulls/1/merge'"

run_case "gh api merge path with only the number quoted blocked" 2 \
  'gh api --method PUT repos/{owner}/{repo}/pulls/"$N"/merge -f merge_method=squash'

run_case "gh api merge path with a substituted number blocked" 2 \
  'gh api -X PUT repos/o/r/pulls/$(gh pr view --json number -q .number)/merge'

run_case "quoted gh api merge path on a continuation line blocked" 2 \
  'cd /x && gh api \
  -H "Accept: application/json" \
  "/repos/o/r/pulls/1/merge" -X PUT'

run_case "quoted gh api merge path inside a substitution blocked" 2 \
  'sha=$(gh api -X PUT "repos/o/r/pulls/1/merge" --jq .sha)'

run_case "graphql mergePullRequest blocked" 2 \
  "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"PR_1\"}) { clientMutationId } }'"

run_case "graphql enablePullRequestAutoMerge blocked" 2 \
  "gh api graphql -f query='mutation(\$id: ID!) {
  enablePullRequestAutoMerge(input: {pullRequestId: \$id}) { clientMutationId }
}' -f id=PR_1"

run_case "graphql merge after a substituted field blocked" 2 \
  "gh api graphql -f id=\$(gh pr view 5 --json id -q .id) -f query='mutation(\$id: ID!) { mergePullRequest(input: {pullRequestId: \$id}) { clientMutationId } }'"

run_case "graphql merge with the query in a variable blocked" 2 \
  "Q='mutation { mergePullRequest(input: {pullRequestId: \"PR_1\"}) { clientMutationId } }'
gh api graphql -f query=\"\$Q\""

run_case "graphql merge with the query in a heredoc blocked" 2 \
  "gh api graphql -f query=\"\$(cat <<'EOF'
mutation { mergePullRequest(input: {pullRequestId: \"PR_1\"}) { clientMutationId } }
EOF
)\""

run_case "graphql merge with the request on stdin blocked" 2 \
  "gh api graphql --input - <<'EOF'
{\"query\": \"mutation { mergePullRequest(input: {pullRequestId: \\\"PR_1\\\"}) { clientMutationId } }\"}
EOF"

run_case "gh api read of a quoted pull path allowed" 0 \
  'gh api "repos/o/r/pulls/5"'

run_case "gh api comment whose body names the merge path allowed" 0 \
  'gh api "repos/o/r/issues/5/comments" -f body="run gh api repos/o/r/pulls/5/merge"'

run_case "gh api field that ends in a merge path allowed" 0 \
  'gh api "repos/o/r/issues/5/comments" -f "body=see /pulls/5/merge"'

run_case "issue comment naming the graphql mutation allowed" 0 \
  'gh issue comment 5 --body "gh api graphql can call mergePullRequest(input: x)"'

run_case "graphql read allowed" 0 \
  "gh api graphql -f query='query { viewer { login } }'"

run_case "graphql comment whose text names the mutation allowed" 0 \
  "gh api graphql -f query='mutation { addComment(input: {subjectId: \"I_1\", body: \"never call mergePullRequest(input)\"}) { clientMutationId } }'"

run_case "quoted merge path in a heredoc PR body allowed" 0 \
  "gh pr create --title \"feat: x\" --body \"\$(cat <<'EOF'
the \"quoted gh api 'repos/o/r/pulls/5/merge' -X PUT\" form
EOF
)\""

run_case "quoted merge path in a commit message allowed" 0 \
  "git commit -m \"fix: block gh api 'repos/o/r/pulls/5/merge' and mergePullRequest(input)\""

run_case "quoted merge subcommand blocked" 2 \
  'gh pr "merge" 5'

run_case "merge in a double-quoted substitution blocked" 2 \
  'out="$(gh pr merge 5 --squash)"'

run_case "gh api merge in a double-quoted substitution blocked" 2 \
  'sha="$(gh api -X PUT "repos/o/r/pulls/5/merge" --jq .sha)"'

run_case "merge between two apostrophes in prose blocked" 2 \
  'echo "it'"'"'s ready"; gh pr merge 5; echo "it'"'"'s done"'

run_case "merge in a comment allowed" 0 \
  "# don't gh pr merge 5
gh pr view 5"

run_case "merge text in a body beside a substitution allowed" 0 \
  'gh pr create --title t --body "$(date): the gate blocks gh pr merge"'

# Bypass env var must allow anything through.
jq -n --arg cmd 'gh pr merge 123' '{tool_input:{command:$cmd}}' \
  | SKIP_MERGE_GATE=1 bash "$SUT" >/dev/null 2>&1
if [ $? -eq 0 ]; then
  echo "PASS: bypass env allows merge (exit 0)"
  pass=$((pass + 1))
else
  echo "FAIL: bypass env allows merge — expected exit 0"
  fail=$((fail + 1))
fi

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
