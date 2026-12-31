#!/usr/bin/env bash
# Regression tests for hooks/git-cmd-lib.sh — the shared git command tokenizer.
#
# Every case here is a command form the gates' old detection got wrong. The
# literal substring `*"git commit"*` they fell back to matched no git-level
# option and not even a double space, while matching the same words inside a
# quoted string. Both directions are asserted: forms that MUST be seen, and
# data that must NOT be mistaken for a command.
# Run: bash git-cmd-lib.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=hooks/git-cmd-lib.sh
. "$SCRIPT_DIR/../hooks/git-cmd-lib.sh"

pass=0
fail=0

check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 — expected '$2', got '$3'"
    fail=$((fail + 1))
  fi
}

count() { # count <name> <subcommand> <expected-n> <command>
  git_cmd_scan "$2" "$4"
  check "$1" "$3" "$GIT_CMD_N"
}

# --- forms that bypassed the literal substring -------------------------------
count "plain commit detected"              commit 1 'git commit -m "feat: x"'
count "--no-pager commit detected"         commit 1 'git --no-pager commit -m "feat: x"'
count "double space commit detected"       commit 1 'git  commit -m "feat: x"'
count "tab before commit detected"         commit 1 'git	commit -m "feat: x"'
count "-c config commit detected"          commit 1 'git -c user.name=x commit -m "feat: x"'
count "--git-dir commit detected"          commit 1 'git --git-dir=/tmp/r/.git commit -m "feat: x"'
count "-C path commit detected"            commit 1 'git -C /tmp/r commit -m "feat: x"'
count "--paginate push detected"           push   1 'git --paginate push origin main'
count "--no-pager push detected"           push   1 'git --no-pager push origin main'
count "--git-dir + --work-tree push"       push   1 'git --git-dir=.git --work-tree=. push origin main'
count "sudo git push detected"             push   1 'sudo git push origin main'
count "env-prefixed push detected"         push   1 'GIT_TRACE=1 git push origin main'

# --- data that must NOT be read as a command ---------------------------------
count "quoted commit in grep pattern"      commit 0 "grep -n 'git commit' hooks/x.sh"
count "commit words inside a message"      commit 0 'echo "remember to git commit later"'
count "push words inside a message"        push   0 'git commit -m "then run git push origin main"'
count "separator inside quotes not split"  push   0 'git commit -m "a; git push origin main"'
count "unrelated subcommand"               commit 0 'git status --short'
count "push is not commit"                 commit 0 'git push origin main'
count "commit is not push"                 push   0 'git commit -m "feat: x"'
count "filename containing push"           push   0 'cat hooks/pre-push-verify-gate.sh'

# --- here-document bodies: data unless the shell runs them --------------------
count "quoted heredoc body line is data"   checkout 0 "git status --short && cat > notes.md <<'EOF'
Steps:
git checkout -b feature-x
EOF"
count "unquoted heredoc body is data"      checkout 0 'cat > notes.md <<EOF
git checkout -b feature-x
EOF'
count "<<- body ends at a tabbed delimiter" checkout 0 $'cat <<-EOF\n\tgit checkout -b x\n\tEOF\necho done'
count "quoted delimiter holding a space"   checkout 0 "cat <<'END OF'
git checkout -b x
END OF"
count "two heredocs on one line"           checkout 0 'cat <<A <<B
git checkout -b x
A
git checkout -b y
B'
count "commit with a -F - heredoc message" commit   1 "git commit -F - <<'EOF'
feat: x
EOF"
count "command after a heredoc is seen"    checkout 1 "cat > notes.md <<'EOF'
text
EOF
git checkout -b feature-x"
count "command after two heredocs is seen" push     1 'cat <<A <<B
a
A
b
B
git push origin main'
count "command on the opening line seen"   checkout 1 "cat > notes.md <<'EOF' && git checkout -b x
body
EOF"
count "body fed to bash runs"              checkout 1 "bash <<'EOF'
git checkout -b feature-x
EOF"
count "substitution in unquoted body runs" checkout 1 'cat > notes.md <<EOF
branch: $(git checkout -b feature-x)
EOF'
count "here-string opens no body"          push     1 'cat <<<word
git push origin main'
count "arithmetic shift opens no body"     push     1 'echo $(( 1 << n ))
git push origin main
n'
count "<< inside a comment opens no body"  push     1 '# cat <<EOF
git push origin main
EOF'
count "\${#x} is not a comment"            push     1 'n=${#x}; git push origin main'

# --- every invocation, not just the first ------------------------------------
count "two pushes joined by &&"            push   2 'git push -u origin main && git push origin feature-a'
count "two pushes on separate lines"       push   2 'git push origin feature-a
git push origin main'
count "two pushes joined by ;"             push   2 'git push origin a; git push origin b'
count "two pushes joined by ||"            push   2 'git push origin a || git push origin b'
count "commit then push counted once each" push   1 'git commit -m "feat: x" && git push origin main'
count "backslash continuation is one push" push   1 'git push \
  origin main'

# --- shell grouping keeps the command word reachable --------------------------
# Regression: with ( ) { } treated as ordinary characters, the first token of
# `(git commit -m x)` was "(git" and of `{ git commit; }` was "{" — neither
# equals "git", so all of these slipped past every gate.
count "subshell commit detected"          commit 1 '(git commit -m "x")'
count "subshell no-arg commit detected"   commit 1 '(git commit)'
count "command substitution detected"     commit 1 'x=$(git commit -m "x")'
count "brace group detected"              commit 1 '{ git commit -m "x"; }'
count "subshell push detected"            push   1 '(git push origin main)'
count "nested groups detected"            push   1 '( { git push origin main; } )'
count "grouping chars in quotes are data" commit 0 'echo "(git commit -m x)"'

# --- a command that a quoted span runs ------------------------------------------
count "double-quoted substitution"        push   1 'x="$(git push origin main)"'
count "substitution beside other text"    push   1 'echo "out: $(git push origin main) done"'
count "backticks in double quotes"        push   1 'echo "`git push origin main`"'
count "bare backticks"                    push   1 'x=`git push origin main`'
count "script of bash -c"                 push   1 "git status && bash -c 'git push origin main'"
count "nested double-quoted substitution" push   1 'x="$(echo "$(git push origin main)")"'
count "beside a push of its own"          push   2 'x="$(git push origin a)" && git push origin b'
count "in an unquoted heredoc in a substitution" push 1 'git commit -m "$(cat <<EOF
feat: x $(git push origin main)
EOF
)"'
count "escaped substitution is data"      push   0 'echo "\$(git push origin main)"'
count "single-quoted substitution is data" push  0 "echo '\$(git push origin main)'"
count "prose in a substituted heredoc is data" push 0 "git commit -m \"\$(cat <<'EOF'
docs: don't run (git push origin main
git push origin main and \$(git push)
EOF
)\""
count "a quoted phrase in that heredoc is data" push 0 "git commit -m \"\$(cat <<'EOF'
docs: never \"a; git push origin main\" by hand
EOF
)\""
count "that commit is still one commit"   commit 1 "git commit -m \"\$(cat <<'EOF'
docs: don't run (git push origin main
EOF
)\" --no-verify"

git_cmd_scan commit 'git commit -m "docs: $(date) x" --no-verify'
check "a substitution does not split the arguments" '-m|docs: $(date) x|--no-verify|' \
  "$(printf '%s\n' "${GIT_CMD_ARGS[0]}" | tr '\n' '|')"

git_cmd_scan push 'cd /tmp/a && x="$(git push origin b)" && git push origin c'
check "a quoted command inherits the cd" "/tmp/a" "${GIT_CMD_CPATH[0]}"

git_cmd_scan push '(cd /tmp/a && x="$(git push origin b)"); git push origin c'
check "a quoted command in a group inherits its cd" "/tmp/a" "${GIT_CMD_CPATH[0]}"
check "which does not leak past the group" "" "${GIT_CMD_CPATH[1]}"

git_cmd_scan push 'x="$(cd /tmp/a && git push origin b)"; git push origin c'
check "a cd inside a quoted command applies there" "/tmp/a" "${GIT_CMD_CPATH[0]}"
check "and does not leak out of it" "" "${GIT_CMD_CPATH[1]}"

# --- a redirection is no argument ----------------------------------------------
args() { # args <name> <subcommand> <expected, joined by |> <command>
  git_cmd_scan "$2" "$4"
  check "$1" "$3" "$(printf '%s' "${GIT_CMD_ARGS[0]:-<none>}" | tr '\n' '|')"
}
args "2>&1 is dropped"                    push 'origin'      'git push origin 2>&1'
args "2>&1 before a pipe"                 push 'origin'      'git push origin 2>&1 | tail -2'
args "a target after a space"             push 'origin'      'git push origin > out.txt'
args "a target glued to the operator"     push 'origin'      'git push origin >>out.txt 2>/dev/null'
args "a redirection glued to a word"      push 'origin|main' 'git push origin main>/dev/null'
args "a redirection between words"        push 'origin|main' 'git push origin 2>/dev/null main'
args "&> does not end the command"        push 'origin|main' 'git push &>log origin main'
args "a quoted target"                    push 'origin'      'git push origin > "my log.txt"'
args "an input and a here-string"         push 'origin'      'git push origin <in <<<word'
args "a closed descriptor"                push 'origin'      'git push origin 2>&-'
args "a number that is a word stays"      push 'origin|2'    'git push origin 2 >out'
args "a quoted > is data"                 commit '-m|a > b'  'git commit -m "a > b" 2>&1'
args "an escaped > is data"               commit '-m|a>b'    'git commit -m a\>b'
count "a redirection before the command"  push   1 '2>&1 >log git push origin main'
count "a command after a redirection"     push   1 'make >log 2>&1; git push origin main'
count "a command after a background job"  push   1 'make >log & git push origin main'
count "a process substitution runs"       push   1 'cat <(git push origin main)'
count "an output process substitution"    push   1 'make > >(git push origin main)'
count "a redirection target is no command" push  0 'echo x > git push'
args "a redirection after a quoted substitution" push '$(git remote)|main' 'git push "$(git remote)" 2>&1 main'

# --- cd context ----------------------------------------------------------------
git_cmd_scan commit 'cd /tmp/repo && git commit -m "x"'
check "leading cd becomes the cpath" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit '(cd /tmp/repo && git commit -m "x")'
check "cd inside a subshell becomes the cpath" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

# The shape that let a commit onto main: the cd target is a variable, so the
# literal `$R` reached git_cmd_repo, which discards it and falls back to the
# session repo — a different repo, on a legal branch, silently allowed.
git_cmd_scan commit 'R=/tmp/repo; cd "$R" && git commit -m "x"'
check "variable cd target expands" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'R=/tmp/repo; cd "${R}" && git commit -m "x"'
check "braced variable cd target expands" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'R=/tmp/repo; git -C "$R" commit -m "x"'
check "variable -C path expands" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'R=/tmp/first; R=/tmp/second; cd "$R" && git commit -m "x"'
check "reassignment wins" "/tmp/second" "${GIT_CMD_CPATH[0]}"

# `$SP` must not be substituted inside `$SPDIR`, which is how the shell reads it.
git_cmd_scan commit 'SP=/tmp/short; SPDIR=/tmp/long; cd "$SPDIR" && git commit -m "x"'
check "longer name is not shadowed by a prefix" "/tmp/long" "${GIT_CMD_CPATH[0]}"

# An assignment that is itself unexpanded resolves to nothing useful, so the
# target must stay literal rather than become a wrong path.
git_cmd_scan commit 'R=$HOME/repo; cd "$R" && git commit -m "x"'
check "unexpanded assignment is not recorded" '$R' "${GIT_CMD_CPATH[0]}"

# An assignment AFTER the use cannot have applied at cd time.
git_cmd_scan commit 'cd "$R" && git commit -m "x"; R=/tmp/repo'
check "later assignment does not apply retroactively" '$R' "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'cd "/tmp/my repo" && git commit -m "x"'
check "quoted cd path keeps its space" "/tmp/my repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'make build && cd /tmp/repo && git commit -m "x"'
check "cd after another command still counts" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

# A cd inside a group must not apply after the group closes: treating it as
# still in effect would judge the later commit against the wrong repo — a false
# ALLOW, strictly worse than the missed cd this feature fixes.
git_cmd_scan commit '(cd /tmp/repo && git status); git commit -m "x"'
check "cd does not leak out of the group" "" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'cd /tmp/a && git -C /tmp/b commit -m "x"'
check "-C wins over the cd context" "/tmp/b" "${GIT_CMD_CPATH[0]}"

# --- -C / --git-dir path extraction ------------------------------------------
git_cmd_scan commit 'git -C /tmp/repo commit -m "feat: x"'
check "bare -C path extracted" "/tmp/repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'git -C "/tmp/my repo" commit -m "feat: x"'
check "quoted -C path keeps its space" "/tmp/my repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit "git -C '/tmp/my repo' commit -m 'feat: x'"
check "single-quoted -C path keeps its space" "/tmp/my repo" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'git --git-dir=/tmp/repo/.git commit -m "feat: x"'
check "--git-dir= path extracted" "/tmp/repo/.git" "${GIT_CMD_CPATH[0]}"

git_cmd_scan commit 'git commit -m "feat: x"'
check "no -C leaves cpath empty" "" "${GIT_CMD_CPATH[0]}"

git_cmd_scan push 'git push origin main && git -C /tmp/other push origin main'
check "per-invocation cpath: first" "" "${GIT_CMD_CPATH[0]}"
check "per-invocation cpath: second" "/tmp/other" "${GIT_CMD_CPATH[1]}"

# --- arguments after the subcommand ------------------------------------------
# Args are newline-joined so a multi-word value keeps its boundary; rendered
# with spaces here only to keep the expectation readable.
git_cmd_scan push 'git --no-pager push --force-with-lease origin feat/x'
check "args exclude git-level options" "--force-with-lease origin feat/x" \
  "$(printf '%s' "${GIT_CMD_ARGS[0]}" | tr '\n' ' ')"

git_cmd_scan commit 'git commit -m "feat: add the login form" --no-verify'
check "a multi-word arg stays one token" "3" \
  "$(printf '%s\n' "${GIT_CMD_ARGS[0]}" | wc -l | tr -d ' ')"

# --- commit message extraction -------------------------------------------------
msg() { # msg <name> <expected> <command>
  git_cmd_scan commit "$3"
  check "$1" "$2" "$(git_commit_message "${GIT_CMD_ARGS[0]}")"
}
msg "-m quoted"            "feat: x"  'git commit -m "feat: x"'
msg "-m single-quoted"     "feat: x"  "git commit -m 'feat: x'"
msg "-m bare word"         "wip"      'git commit -m wip'
msg "-mvalue attached"     "wip"      'git commit -mwip'
msg "-am combined"         "feat: x"  'git commit -am "feat: x"'
msg "-amvalue attached"    "wip"      'git commit -amwip'
msg "--message="           "feat: x"  'git commit --message="feat: x"'
msg "--message separate"   "feat: x"  'git commit --message "feat: x"'
msg "multi-word survives"  "feat: add the login form" 'git commit -m "feat: add the login form"'
msg "first -m of several"  "feat: x"  'git commit -m "feat: x" -m "body text"'
msg "no message"           ""         'git commit --amend'
msg "--amend is not a message" ""     'git commit --amend --no-edit'

reuse() { # reuse <name> <expected-yes|no> <command>
  git_cmd_scan commit "$3"
  local got=no
  git_commit_reuses_message "${GIT_CMD_ARGS[0]}" && got=yes
  check "$1" "$2" "$got"
}
reuse "-C HEAD reuses"                 yes 'git commit -C HEAD'
reuse "-c HEAD reuses"                 yes 'git commit -c HEAD'
reuse "--reuse-message reuses"         yes 'git commit --reuse-message=HEAD'
reuse "plain -m does not reuse"        no  'git commit -m "feat: x"'
reuse "-c inside the message is data"  no  'git commit -m "wip: pass -c to jq"'
reuse "git -C before subcommand"       no  'git -C /tmp/r commit -m "feat: x"'

# --- which pushes publish code ------------------------------------------------
publishes() { # publishes <name> <expected-yes|no> <args>
  local want="$2" got="no"
  git_push_publishes_code "$3" && got="yes"
  check "$1" "$want" "$got"
}

publishes "branch push publishes"              yes 'origin main'
publishes "bare push publishes"                yes ''
publishes "force push publishes"               yes '--force origin main'
publishes "--follow-tags publishes"            yes '--follow-tags'
publishes "--follow-tags with remote"          yes '--follow-tags origin'
publishes "--tags with a branch refspec"       yes '--tags origin feature'
publishes "mixed delete and branch publishes"  yes 'origin :dead main'
publishes "bare --tags is exempt"              no  '--tags'
publishes "--tags after remote is exempt"      no  'origin --tags'
publishes "--delete is exempt"                 no  '--delete origin dead'
publishes "-d is exempt"                       no  '-d origin dead'
publishes "colon delete refspec is exempt"     no  'origin :dead'
publishes "push-option value not a refspec"    no  '--push-option=ci.skip origin --tags'
publishes "-o value is not taken for a refspec" no  '-o ci.skip origin --tags'

# --- the words of one push ------------------------------------------------------
words() { # words <name> <expected, space-joined> <args>
  check "$1" "$2" "$(git_push_words "$3" | tr '\n' ' ' | sed 's/ $//')"
}

words "remote and refspec pass through"        'origin main'            'origin main'
words "-o loses its value"                     'origin main'            '-o ci.skip origin main'
words "--push-option loses its value"          'origin main'            '--push-option ci.skip origin main'
words "--repo, --receive-pack, --exec too"     'main'                   '--repo origin --receive-pack x --exec y main'
words "a flag without a value stays"           '--force origin main'    '--force origin main'
words "an option=value word stays whole"       '--push-option=x origin' '--push-option=x origin'
# From a directory holding a match, so an expanded glob would show.
glob_dir=$(mktemp -d "${TMPDIR:-/tmp}/push-words-glob.XXXXXX") || exit 1
mkdir -p "$glob_dir/+refs" && : >"$glob_dir/+refs/x"
cd "$glob_dir" || exit 1
words "a glob refspec is not expanded"         'origin +refs/*'         'origin +refs/*'
cd - >/dev/null || exit 1
words "no arguments give no words"             ''                       ''

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
