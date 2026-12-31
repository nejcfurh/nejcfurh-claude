#!/usr/bin/env bash
# Regression tests for leak_scan in hooks/leak-patterns-lib.sh — the matcher
# the leak gates and the retro pre-flight share. Text passed as an argument
# and text piped on stdin must scan the same, because a pre-flight that pipes
# into a function reading only $1 scans an empty string and reports clean.
# Run: bash leak-patterns-lib.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1

# shellcheck source=hooks/leak-patterns-lib.sh
. "$SCRIPT_DIR/../hooks/leak-patterns-lib.sh"

pass=0
fail=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 (expected '$2', got '$3')"
    fail=$((fail + 1))
  fi
}

# Isolated before the first scan: the defaults read the real projects folder and pattern
# list, so a case that runs earlier depends on whatever this machine has worked on.
FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/leaklib.XXXXXX")" || exit 1
trap 'rm -rf "$FIXTURE"' EXIT
export CLAUDE_LEAK_PATTERNS="$FIXTURE/no-patterns"
export CLAUDE_PROJECTS_DIR="$FIXTURE/projects"

# Assembled at runtime so this file holds no literal ticket key for the commit gate to match.
dirty="fix the parser bug from $(printf 'AB%s' C)-1234"
clean="fix the parser bug"

check "a ticket key passed as an argument is found" " ticket-key" "$(leak_scan "$dirty")"
check "a ticket key piped on stdin is found" " ticket-key" "$(printf '%s\n' "$dirty" | leak_scan)"
check "clean text as an argument is clean" "" "$(leak_scan "$clean")"
check "clean text on stdin is clean" "" "$(printf '%s\n' "$clean" | leak_scan)"
check "an explicit empty argument does not read stdin" "" "$(printf '%s\n' "$dirty" | leak_scan "")"

# A guarded repo is itself in the project list, so its own name and owner are derived
# terms too. --repo excludes that identity without unprotecting any other project.
mkdir -p "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-selfowner-selfrepo" \
  "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-selfdir" \
  "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-otherclient-portal" \
  "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-wtname"
SELF="$FIXTURE/selfdir"
git init -q "$SELF" 2>/dev/null || exit 1
git -C "$SELF" remote add origin git@github.com:selfowner/selfrepo.git
git -C "$SELF" -c user.email=t@example.com -c user.name=T commit -q --allow-empty -m seed
git -C "$SELF" worktree add -q "$FIXTURE/wtname" 2>/dev/null || exit 1

own='"repo": "selfowner/selfrepo"'
check "the repo's own name is a hit when no repo is named" " project-name" "$(leak_scan "$own")"
check "the repo's own origin owner and name pass with --repo" "" "$(leak_scan --repo "$SELF" "$own")"
check "the repo's own checkout folder name passes with --repo" "" "$(leak_scan --repo "$SELF" "the selfdir checkout")"
check "--repo works on stdin" "" "$(printf '%s\n' "$own" | leak_scan --repo "$SELF")"
check "another project's name still blocks with --repo" " project-name" "$(leak_scan --repo "$SELF" "work for otherclient")"
check "a worktree resolves to the main checkout's identity" "" "$(leak_scan --repo "$FIXTURE/wtname" "selfdir selfowner selfrepo")"
check "a worktree's own folder name is not excluded" " project-name" "$(leak_scan --repo "$FIXTURE/wtname" "the wtname branch")"
check "an https origin is parsed the same way" "" "$(git -C "$SELF" remote set-url origin https://github.com/selfowner/selfrepo.git && leak_scan --repo "$SELF" "$own")"

# Every project folder under home starts with the encoded home path. The login name
# in it is the machine's, so naming any path under home must not read as a project.
mkdir -p "$CLAUDE_PROJECTS_DIR/-Users-loginname-Projects-acmecorp-portal" \
  "$CLAUDE_PROJECTS_DIR/-Users-loginname" \
  "$CLAUDE_PROJECTS_DIR/-Users-loginnamex-Projects-sibling"
as_login() { HOME=/Users/loginname leak_scan "$1"; }
check "the home login name is not a project term" "" "$(as_login "cd /Users/loginname/Projects && ls")"
check "the encoded home path is not a project term" "" "$(as_login "/tmp/-Users-loginname-Projects-x/scratchpad")"
check "a project under home is still a term" " project-name" "$(as_login "work for acmecorp")"
check "a folder that only shares the login as a prefix keeps its name" " project-name" "$(as_login "the loginnamex folder")"

# Generic words in a project's path are stopwords; the project's distinctive segment
# still protects it.
mkdir -p "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-zenithco-review"
check "a generic segment like review is not a project term" "" "$(leak_scan "an independent review of the diff")"
check "the same project's distinctive segment still blocks" " project-name" "$(leak_scan "the zenithco project")"
mkdir -p "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-cwd-vantaco"
check "a generic segment like cwd is not a project term" "" "$(leak_scan "test: read the real cwd of the process")"
check "a project with a cwd segment still blocks on its distinctive one" " project-name" "$(leak_scan "the vantaco repo")"

mkdir -p "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-local-video-brightco"
check "the generic segments local and video are not project terms" "" "$(leak_scan "record the videos with a local video tool")"
check "a project with those segments still blocks on its distinctive one" " project-name" "$(leak_scan "the brightco repo")"

# A session that ran in a scratch or system temp folder leaves a project folder too.
mkdir -p "$CLAUDE_PROJECTS_DIR/-private-tmp-claude-501-s-1220-scratchpad-gauge-fx" \
  "$CLAUDE_PROJECTS_DIR/-tmp-claude-1000-sprocket" \
  "$CLAUDE_PROJECTS_DIR/-private-var-folders-6s-j8771-T-lantern-5eeA3u" \
  "$CLAUDE_PROJECTS_DIR/-private-tmp-harborco"
check "scratch and temp folder segments are not project terms" "" "$(leak_scan "gauge the sprocket and the lantern folders in the scratchpad")"
check "a clone directly under /tmp is still a project" " project-name" "$(leak_scan "the harborco repo")"

# A Claude worktree folder is the parent project plus `--claude-worktrees-<branch>-<hex>`.
# Its branch words are task vocabulary; only the parent is a project. The parent has no
# folder of its own here, so the last case proves the mapping keeps it.
mkdir -p "$CLAUDE_PROJECTS_DIR/-Users-x-Projects-quillcorp--claude-worktrees-tidy-widget-a1b2c3"
check "a worktree folder's branch words are not project terms" "" "$(leak_scan "tidy the widget")"
check "a worktree folder still protects its parent project" " project-name" "$(leak_scan "the quillcorp repo")"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
