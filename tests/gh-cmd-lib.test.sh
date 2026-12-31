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

check "a spaced shift inside arithmetic opens no heredoc" \
  'echo $(( 1 << n ))
gh stack add -Am msg' \
  "$(gh_cmd_scrub_heredocs 'echo $(( 1 << n ))
gh stack add -Am msg')"

check "a spaced shift inside nested arithmetic opens no heredoc" \
  'x=$(( (1 << n) + 1 ))
gh pr merge 1' \
  "$(gh_cmd_scrub_heredocs 'x=$(( (1 << n) + 1 ))
gh pr merge 1')"

check "a heredoc fed to a shell keeps its body, which runs" \
  "bash << EOF
gh stack add -Am msg
EOF" \
  "$(gh_cmd_scrub_heredocs "bash << EOF
gh stack add -Am msg
EOF")"

check "a heredoc piped into a shell keeps its body" \
  "cat <<'EOF' | sh
gh pr merge 1
EOF" \
  "$(gh_cmd_scrub_heredocs "cat <<'EOF' | sh
gh pr merge 1
EOF")"

check "a word that only contains a shell name does not keep the body" \
  "cat <<EOF > bash-notes.md" \
  "$(gh_cmd_scrub_heredocs "cat <<EOF > bash-notes.md
gh pr merge 1
EOF")"

check "<<- ends at a tab-indented delimiter" \
  "cat <<-EOF
gh pr merge 1" \
  "$(gh_cmd_scrub_heredocs "$(printf 'cat <<-EOF\n\tbody\n\tEOF\ngh pr merge 1')")"

# --- gh_cmd_unquote … blank --------------------------------------------------------
check "a single-quoted span is blanked" \
  "grep -nE '' README.md" \
  "$(gh_cmd_unquote "grep -nE 'foo|gh pr' README.md" blank)"

check "a double-quoted span with no expansion is blanked" \
  'grep -nE "" README.md' \
  "$(gh_cmd_unquote 'grep -nE "foo|gh pr" README.md' blank)"

check "a command that a double-quoted span runs is written out" \
  'gh pr list
;
echo ""' \
  "$(gh_cmd_unquote 'echo "n: $(gh pr list)"' blank)"

check "a command in backticks is written out" \
  'gh pr list
;
echo ""' \
  "$(gh_cmd_unquote 'echo "n: `gh pr list`"' blank)"

check "a quoted span that crosses lines is blanked as one" \
  'git commit -m ""
gh pr list' \
  "$(gh_cmd_unquote 'git commit -m "docs: note
gh pr create is gated"
gh pr list' blank)"

check "an apostrophe inside double quotes does not open a single-quoted span" \
  'echo ""; gh pr view 5; echo ""' \
  "$(gh_cmd_unquote 'echo "don'"'"'t"; gh pr view 5; echo "it'"'"'s"' blank)"

check "an escaped quote opens no span" \
  "echo \\'; gh pr view 5; echo \\'" \
  "$(gh_cmd_unquote "echo \\'; gh pr view 5; echo \\'" blank)"

check "a comment is blanked, so its apostrophe opens no span" \
  '
gh pr view 5' \
  "$(gh_cmd_unquote "# it's
gh pr view 5
# that's all" blank)"

check "a # inside a word is not a comment" \
  'echo a#b; gh pr view 5' \
  "$(gh_cmd_unquote 'echo a#b; gh pr view 5' blank)"

check "a heredoc body is removed before quotes are blanked" \
  "cat >f " \
  "$(gh_cmd_unquote "cat >f <<'EOF'
gh pr comment 4
EOF" blank)"

check "a quoted plain word loses its quotes" \
  'git pull -mx --base=feat/a' \
  "$(gh_cmd_unquote "git \"pull\" -m'x' \"--base=feat/a\"" blank)"

check "the script of sh -c is written out" \
  "gh pr view 5
;
bash -lc ''" \
  "$(gh_cmd_unquote "bash -lc 'gh pr view 5'" blank)"

check "an escaped substitution runs nothing" \
  'echo ""' \
  "$(gh_cmd_unquote 'echo "\$(gh pr list) \`gh pr list\`"' blank)"

check "an unbalanced heredoc body in a substitution stays data" \
  "cat  -

;
git commit -m \"\" && git push" \
  "$(gh_cmd_unquote "git commit -m \"\$(cat <<'EOF' -
don't (1) say \"gh pr merge\" x)
EOF
)\" && git push" blank)"

check "an unquoted heredoc keeps only what its substitutions run" \
  "gh pr list
;
cat  > n
echo after" \
  "$(gh_cmd_unquote 'cat <<EOF > n
it'"'"'s $(gh pr list) gh pr merge
EOF
echo after' blank)"

check "a body fed to a shell is written out" \
  "gh pr merge 1

;
bash " \
  "$(gh_cmd_unquote "bash <<'EOF'
gh pr merge 1
EOF" blank)"

check "a here-string and a shift open no heredoc" \
  'grep x <<<WORD
echo $(( 1 << n ))
gh pr merge 1' \
  "$(gh_cmd_unquote 'grep x <<<WORD
echo $(( 1 << n ))
gh pr merge 1' blank)"

check "a backslash-continued line is joined" \
  'gh pr    merge 1' \
  "$(gh_cmd_unquote 'gh pr \
  merge 1' blank)"

check "without blank, a span of several words keeps its quotes" \
  'gh pr comment 5 --body "a b"' \
  "$(gh_cmd_unquote 'gh pr "comment" 5 --body "a b"')"

check "a shift opens no heredoc when a later line reads like its end" \
  'echo $(( 1 << n ))
gh pr merge 1
n' \
  "$(gh_cmd_unquote 'echo $(( 1 << n ))
gh pr merge 1
n' blank)"

check "a delimiter that holds a space ends its heredoc" \
  'cat  -
gh pr view 5' \
  "$(gh_cmd_unquote "cat <<'END OF' -
gh pr merge 1
END OF
gh pr view 5" blank)"

check "inline, a quoted command becomes a group at the end of its command" \
  'cd /r && x="$(gh pr list)"
(gh pr list
)
; ls' \
  "$(gh_cmd_unquote 'cd /r && x="$(gh pr list)"; ls' inline)"

check "inline, quotes inside a substitution stay inside the span" \
  'x="a $(echo \"b c\")"
(echo "b c"
)
' \
  "$(gh_cmd_unquote 'x="a $(echo "b c")"' inline)
"

mkdir "${TMPDIR:-/tmp}/noperl.$$" && ln -s "$(command -v tr)" "$(command -v sed)" "$(command -v awk)" "${TMPDIR:-/tmp}/noperl.$$/"
check "without perl, heredoc bodies and quoted spans still go" \
  "git commit -m  && gh pr merge 1" \
  "$(PATH="${TMPDIR:-/tmp}/noperl.$$" gh_cmd_unquote 'git commit -m "gh pr merge" && gh pr merge 1' blank | sed 's/ *$//')"
rm -r "${TMPDIR:-/tmp}/noperl.$$"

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
check "a tab after cd" "/repo/a" "$(gh_cmd_cd_target "$(printf 'cd\t/repo/a && gh pr create')")"
check "a word starting with cd is not cd" "" "$(gh_cmd_cd_target 'cdx /repo/a && gh pr create')"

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
check "another field holding body=@ in its name is not read as that file" "somebody=@b.md" "$(gh_cmd_body_files 'gh api x -F somebody=@b.md')"
check "-F <path>, gh's short --body-file" "b.md" "$(gh_cmd_body_files 'gh pr create --title t -F b.md')"
check "-F with a quoted path" "my body.md" "$(gh_cmd_body_files 'gh pr comment 4 -F "my body.md"')"
check "--field <path> as the old gate read it" "b.md" "$(gh_cmd_body_files 'gh api x --field b.md')"
check "--notes-file, the release body" "n.md" "$(gh_cmd_body_files 'gh release create v1 --notes-file n.md')"
check "--notes-file= form" "n.md" "$(gh_cmd_body_files 'gh release create v1 --notes-file=n.md')"
check "a flag after -F is not a path" "" "$(gh_cmd_body_files 'gh pr create -F --fill')"
check "a command with no body file gives nothing" "" "$(gh_cmd_body_files 'gh pr view 1 --json body')"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
