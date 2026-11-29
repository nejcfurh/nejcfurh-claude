#!/usr/bin/env bash
# Tests for hooks/gh-cmd-lib.sh, the parsing the gh gates share.
# Run: bash gh-cmd-lib.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=hooks/gh-cmd-lib.sh
. "$SCRIPT_DIR/../hooks/gh-cmd-lib.sh"

pass=0
fail=0

check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1"
    printf '    expected: %s\n    actual:   %s\n' "$2" "$3"
    fail=$((fail + 1))
  fi
}

# --- gh_cmd_scrub_heredocs ------------------------------------------------------
check "a heredoc body is removed and the opening line stays" \
  "gh pr create --body-file - <<'EOF'
echo after" \
  "$(gh_cmd_scrub_heredocs "gh pr create --body-file - <<'EOF'
gh pr merge 1
EOF
echo after")"

check "an unquoted delimiter is recognised" \
  "cat <<EOF" \
  "$(gh_cmd_scrub_heredocs "cat <<EOF
body
EOF")"

check "a delimiter after a space is recognised" \
  "cat << EOF" \
  "$(gh_cmd_scrub_heredocs "cat << EOF
body
EOF")"

check "a double-quoted delimiter is recognised" \
  'cat <<"END_X"' \
  "$(gh_cmd_scrub_heredocs 'cat <<"END_X"
body
END_X')"

check "a here-string opens no heredoc, so the next line stays" \
  "grep x <<<EOF_TEXT
gh pr merge 1" \
  "$(gh_cmd_scrub_heredocs "grep x <<<EOF_TEXT
gh pr merge 1")"

check "a command without a heredoc is unchanged" \
  "gh pr view 1 && gh pr list" \
  "$(gh_cmd_scrub_heredocs "gh pr view 1 && gh pr list")"

# --- gh_cmd_strip_literals ------------------------------------------------------
check "a single-quoted span is blanked" \
  "grep -nE '' README.md" \
  "$(gh_cmd_strip_literals "grep -nE 'foo|gh pr' README.md")"

check "a double-quoted span with no expansion is blanked" \
  'grep -nE "" README.md' \
  "$(gh_cmd_strip_literals 'grep -nE "foo|gh pr" README.md')"

check "a double-quoted span that runs a command is kept" \
  'echo "n: $(gh pr list)"' \
  "$(gh_cmd_strip_literals 'echo "n: $(gh pr list)"')"

check "a double-quoted span with a backtick is kept" \
  'echo "n: `gh pr list`"' \
  "$(gh_cmd_strip_literals 'echo "n: `gh pr list`"')"

check "a quoted span that crosses lines is blanked as one" \
  'git commit -m ""
gh pr list' \
  "$(gh_cmd_strip_literals 'git commit -m "docs: note
gh pr create is gated"
gh pr list')"

check "a heredoc body is removed before quotes are blanked" \
  "cat >f <<''" \
  "$(gh_cmd_strip_literals "cat >f <<'EOF'
gh pr comment 4
EOF")"

# --- gh_cmd_cd_target -----------------------------------------------------------
check "cd then &&" "/repo/a" "$(gh_cmd_cd_target 'cd /repo/a && gh pr create')"
check "cd then ;" "/repo/a" "$(gh_cmd_cd_target 'cd /repo/a; gh pr create')"
check "cd then a newline" "/repo/a" "$(gh_cmd_cd_target 'cd /repo/a
gh pr create')"
check "a double-quoted path with a space" "/repo/a b" "$(gh_cmd_cd_target 'cd "/repo/a b" && gh pr create')"
check "a single-quoted path" "/repo/a" "$(gh_cmd_cd_target "cd '/repo/a' && gh pr create")"
check "extra spaces around the path" "/repo/a" "$(gh_cmd_cd_target 'cd   /repo/a   && gh pr create')"
check "a path with an unexpanded variable resolves to nothing" "" "$(gh_cmd_cd_target 'cd "$ROOT/a" && gh pr create')"
check "no leading cd resolves to nothing" "" "$(gh_cmd_cd_target 'gh pr create && cd /repo/a')"

# --- gh_cmd_body_files ----------------------------------------------------------
check "--body-file with a bare path" "b.md" "$(gh_cmd_body_files 'gh pr create --body-file b.md --base main')"
check "--body-file= form" "b.md" "$(gh_cmd_body_files 'gh pr create --body-file=b.md')"
check "--body-file with a double-quoted path" "b.md" "$(gh_cmd_body_files 'gh pr create --body-file "b.md"')"
check "--body-file with a single-quoted path" "b.md" "$(gh_cmd_body_files "gh pr create --body-file 'b.md'")"
check "a quoted path keeps its space" "my body.md" "$(gh_cmd_body_files 'gh pr create --body-file "my body.md" --base main')"
check "-F body=@file" "b.md" "$(gh_cmd_body_files 'gh api -X PATCH repos/o/r/pulls/1 -F body=@b.md')"
check "--field with the whole pair quoted" "b.md" "$(gh_cmd_body_files 'gh api repos/o/r/pulls/1 --field "body=@b.md"')"
check "-F with only the path quoted" "my body.md" "$(gh_cmd_body_files 'gh api repos/o/r/pulls/1 -F body=@"my body.md"')"
check "two body files give two lines" "a.md
b.md" "$(gh_cmd_body_files 'gh pr comment 1 --body-file a.md; gh pr comment 2 --body-file b.md')"
check "another field holding body=@ in its name is not a body file" "" "$(gh_cmd_body_files 'gh api x -F somebody=@b.md')"
check "a command with no body file gives nothing" "" "$(gh_cmd_body_files 'gh pr view 1 --json body')"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
