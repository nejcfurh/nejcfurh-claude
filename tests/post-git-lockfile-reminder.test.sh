#!/usr/bin/env bash
# Regression tests for hooks/post-git-lockfile-reminder.sh — the PostToolUse hook
# that asks for a reinstall when a git command changed a lockfile.
#
# Each case runs real git in a throwaway upstream+clone pair, then feeds the hook
# the payload that command would produce. The command shapes come from past
# sessions. No package manager is ever run.
# Run: bash post-git-lockfile-reminder.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/post-git-lockfile-reminder.sh"
SETTINGS="$SCRIPT_DIR/../settings.json"

# A failed mktemp must never leak this suite's git commands into the real repo.
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lockfile-reminder.XXXXXX") || exit 1
trap 'rm -r "$TMP"' EXIT
cd "$TMP" || exit 1

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

pass=0
fail=0
case_no=0

check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 — expected '$2', got '$3'"
    fail=$((fail + 1))
  fi
}

# Sets $up and $clone. History, with every date an hour back so that only the
# case's own command falls inside the hook's time window:
#   main   one ── two (lockfile $lock changes) ── three (code only)
#   clone  on main at "one", with branch feat (one code commit) and packages on disk
setup() { # setup [lockfile]
  lock=${1:-pnpm-lock.yaml}
  case_no=$((case_no + 1))
  up="$TMP/up$case_no"
  clone="$TMP/clone$case_no"
  GIT_COMMITTER_DATE="$(($(date +%s) - 3600)) +0000"
  export GIT_COMMITTER_DATE
  git init -q -b main "$up"
  mkdir -p "$up/$(dirname "$lock")"
  echo v1 >"$up/$lock"
  echo one >"$up/code"
  printf 'node_modules\n' >"$up/.gitignore"
  git -C "$up" add -A
  git -C "$up" commit -q -m "chore: one"
  git clone -q "$up" "$clone"
  git -C "$clone" switch -q -c feat
  echo feat >"$clone/feat"
  git -C "$clone" add feat
  git -C "$clone" commit -q -m "feat: x"
  git -C "$clone" switch -q main
  mkdir -p "$clone/$(dirname "$lock")/node_modules"
  echo v2 >"$up/$lock"
  git -C "$up" commit -q -am "chore: two"
  echo three >"$up/code"
  git -C "$up" commit -q -am "chore: three"
  git -C "$clone" fetch -q
  unset GIT_COMMITTER_DATE
}

# The default is long, so several checks can follow one real move on a slow runner.
payload() { # payload <cwd> <command> [duration-ms]
  jq -cn --arg d "$1" --arg c "$2" --argjson ms "${3:-60000}" \
    '{session_id:"s", hook_event_name:"PostToolUse", tool_name:"Bash", cwd:$d,
      tool_input:{command:$c}, tool_response:{stdout:"",stderr:""}, duration_ms:$ms}'
}

hook() { printf '%s' "$1" | (cd "$TMP" && bash "$SUT" 2>"$TMP/err"); }

verdict() { # verdict <payload> [text the message must hold]
  out=$(hook "$1")
  rc=$?
  if [ -s "$TMP/err" ] || [ "$rc" -ne 0 ]; then
    echo "broken $rc"
  elif [ -z "$out" ]; then
    echo silent
  elif printf '%s' "$out" | jq -e --arg t "${2:-install}" '
      .hookSpecificOutput.hookEventName == "PostToolUse"
      and (.hookSpecificOutput.additionalContext | startswith("[lockfile]") and contains($t))' >/dev/null 2>&1; then
    echo fire
  else
    echo "wrong text: $out"
  fi
}

# --- the lockfile changed -----------------------------------------------------
setup
before=$(git -C "$clone" status --porcelain)
git -C "$clone" pull -q --ff-only
check "git pull" fire "$(verdict "$(payload "$clone" 'git pull --ff-only')" 'pnpm install')"
check "the working tree is left as it was" "$before" "$(git -C "$clone" status --porcelain)"
check "git -C <dir> pull from another directory" fire "$(verdict "$(payload "$TMP" "git -C $clone pull --ff-only")")"
check "cd <dir> && git pull" fire "$(verdict "$(payload "$TMP" "cd $clone && git pull --ff-only 2>&1 | tail -3")")"
check "a quoted subcommand" fire "$(verdict "$(payload "$clone" 'git "pull" --ff-only')")"

setup
git -C "$clone" pull -q --ff-only
check "a missing duration" fire "$(verdict "$(payload "$clone" 'git pull' | jq -c 'del(.duration_ms)')")"

setup
git -C "$clone" pull -q --ff-only
check "a duration of the wrong type" fire "$(verdict "$(payload "$clone" 'git pull' | jq -c '.duration_ms = {"a":1}')")"

setup
git -C "$clone" switch -q feat
git -C "$clone" rebase -q origin/main
check "git rebase" fire "$(verdict "$(payload "$clone" 'git rebase origin/main 2>&1 | tail -5')")"

setup
git -C "$clone" switch -q feat
git -C "$clone" pull -q --rebase origin main
check "git pull --rebase" fire "$(verdict "$(payload "$clone" 'git pull --rebase origin main')")"

setup
git -C "$clone" switch -q feat
git -C "$clone" merge -q --no-edit origin/main
check "git merge" fire "$(verdict "$(payload "$clone" 'git merge --no-edit origin/main')")"

setup
git -C "$clone" switch -q -c next --no-track origin/main
check "git switch -c from the new base" fire "$(verdict "$(payload "$clone" 'git switch -c next --no-track origin/main')")"

setup
git -C "$clone" checkout -q --detach origin/main
check "git checkout of another commit" fire "$(verdict "$(payload "$clone" 'git checkout -q --detach origin/main')")"

setup
GIT_COMMITTER_DATE="$(($(date +%s) - 20)) +0000" git -C "$clone" switch -q feat
GIT_COMMITTER_DATE="$(($(date +%s) - 15)) +0000" git -C "$clone" merge -q --no-edit origin/main
git -C "$clone" switch -q --detach
check "an early step of a long compound command" fire \
  "$(verdict "$(payload "$clone" 'git switch feat && git merge --no-edit origin/main && git switch --detach' 25000)")"

# A rebase that stops on a conflict exits non-zero, so the hook first runs at --continue.
setup
git -C "$clone" switch -q feat
echo mine >"$clone/code"
GIT_COMMITTER_DATE="$(($(date +%s) - 3000)) +0000" git -C "$clone" commit -q -am "feat: conflict"
GIT_COMMITTER_DATE="$(($(date +%s) - 600)) +0000" git -C "$clone" rebase -q origin/main >/dev/null 2>&1
echo merged >"$clone/code"
git -C "$clone" add code
GIT_EDITOR=true git -C "$clone" rebase --continue >/dev/null 2>&1
check "git rebase --continue reports the whole rebase" fire \
  "$(verdict "$(payload "$clone" 'git add code && GIT_EDITOR=true git rebase --continue')")"

for pair in package-lock.json:npm yarn.lock:yarn bun.lock:bun packages/app/pnpm-lock.yaml:pnpm; do
  setup "${pair%%:*}"
  git -C "$clone" pull -q --ff-only
  check "${pair%%:*} names ${pair##*:}" fire "$(verdict "$(payload "$clone" 'git pull')" "\`${pair##*:} install\`")"
done

# --- nothing to reinstall -----------------------------------------------------
setup
git -C "$clone" switch -q feat
check "a switch that leaves the lockfile alone" silent "$(verdict "$(payload "$clone" 'git switch feat')")"
check "a pull that moved nothing" silent "$(verdict "$(payload "$clone" 'git pull')")"

setup
GIT_COMMITTER_DATE="$(($(date +%s) - 600)) +0000" git -C "$clone" pull -q --ff-only
check "a move made before this command" silent "$(verdict "$(payload "$clone" 'git pull')")"
check "and it fires when the command ran that long" fire "$(verdict "$(payload "$clone" 'git pull' 900000)")"
echo dirty >"$clone/code"
git -C "$clone" checkout -- code
check "git checkout -- <file>" silent "$(verdict "$(payload "$clone" 'git checkout -- code')")"

setup
rmdir "$clone/node_modules"
git -C "$clone" pull -q --ff-only
check "a checkout with no packages installed" silent "$(verdict "$(payload "$clone" 'git pull')")"

setup
git -C "$clone" switch -q -c own
echo own >"$clone/$lock"
git -C "$clone" commit -q -am "chore: add a package"
check "the session's own lockfile commit after a switch" silent \
  "$(verdict "$(payload "$clone" 'git switch -c own && git commit -am "chore: add a package"')")"

setup
git -C "$clone" pull -q --ff-only
for cmd in 'git pull && pnpm install --frozen-lockfile' 'git pull; pnpm install 2>&1 | tail -3' \
  'git pull && npm ci' 'git pull && yarn' "git pull && bash -c 'pnpm i'"; do
  check "same command installs: $cmd" silent "$(verdict "$(payload "$clone" "$cmd")")"
done
check "an install only named in text does not count" fire \
  "$(verdict "$(payload "$clone" 'git pull && echo "run pnpm install next"')")"

# --- the words as data, right after a real move ---------------------------------
for cmd in 'echo "git pull origin main"' 'git log --oneline --grep "merge"' 'git diff -- docs/rebase.md' \
  'git show HEAD:hooks/pre-git-branch-switch-gate.sh' 'git commit -m "docs: explain git pull"' \
  'git worktree add ../checkout-two origin/main' $'cat <<\'X\' > notes\ngit pull\nX'; do
  check "data: ${cmd%%$'\n'*}" silent "$(verdict "$(payload "$clone" "$cmd")")"
done

# --- hostile payloads -----------------------------------------------------------
check "empty input" silent "$(verdict '')"
check "not JSON" silent "$(verdict 'git pull {')"
check "JSON null" silent "$(verdict 'null')"
check "a JSON array" silent "$(verdict '["git pull"]')"
check "no tool input" silent "$(verdict '{"tool_name":"Bash"}')"
check "command is an object" silent "$(verdict '{"tool_input":{"command":{"git pull":1}}}')"
check "cwd is gone" silent "$(verdict "$(payload "$TMP/none" 'git pull')")"
mkdir "$TMP/plain"
check "cwd is not a repository" silent "$(verdict "$(payload "$TMP/plain" 'git pull')")"
git init -q "$TMP/empty"
check "a repository with no commit" silent "$(verdict "$(payload "$TMP/empty" 'git pull')")"

# --- registration ---------------------------------------------------------------
check "registered for git commands after a Bash call" 'Bash Bash(git *)' "$(jq -r '
  .hooks.PostToolUse[] | .matcher as $m | .hooks[]
  | select(.command | contains("post-git-lockfile-reminder.sh")) | "\($m) \(.if)"' "$SETTINGS")"

echo ""
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
