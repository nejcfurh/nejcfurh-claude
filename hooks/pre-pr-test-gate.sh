#!/usr/bin/env bash
# PreToolUse (Bash, gh pr create): lightweight smoke-test fallback before a
# PR is opened. A fresh /verify-done READY marker in the target checkout is
# trusted as-is (verify-done already ran the CI checks, tests included — scoped
# to the changed files or full, as line 2 of the marker records);
# without one, run the project's test script and block (exit 2) on failure.
# Deliberately writes NO marker after a pass: the marker certifies the full
# CI-equivalent checks, and a tests-only run must not mint that certificate —
# route through /verify-done to establish reusable verification state.
# Bypass: set SKIP_PR_TEST_GATE to any non-empty value.

set -u

[ -n "${SKIP_PR_TEST_GATE:-}" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
case "$cmd" in
  *"gh pr create"*) : ;;
  *) exit 0 ;;
esac

# This hook is wired directly (not through the git dispatcher), so nothing
# has moved us to the checkout the Bash tool is in — the payload's cwd is
# the only signal. Without this, worktree flows test the wrong tree.
payload_cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null)
if [ -n "$payload_cwd" ] && [ -d "$payload_cwd" ]; then
  cd "$payload_cwd" 2>/dev/null || true
fi

# A leading `cd <path> &&` names the target checkout explicitly and wins
# over the cwd (same approach as the push gates; gh has no -C flag).
target=""
target=$(printf '%s\n' "$cmd" | sed -n '1s/^cd[[:space:]]\{1,\}"\([^"]*\)"[[:space:]]*&&.*/\1/p')
[ -n "$target" ] || target=$(printf '%s\n' "$cmd" | sed -n "1s/^cd[[:space:]]\{1,\}'\([^']*\)'[[:space:]]*&&.*/\1/p")
[ -n "$target" ] || target=$(printf '%s\n' "$cmd" | sed -n '1s/^cd[[:space:]]\{1,\}\([^[:space:]]*\)[[:space:]]*&&.*/\1/p')
case "$target" in *'$'*) target="" ;; esac

repo=""
for cand in "$target" "$PWD" "${CLAUDE_PROJECT_DIR:-}"; do
  [ -n "$cand" ] || continue
  [ -d "$cand" ] || continue
  if git -C "$cand" rev-parse --show-toplevel >/dev/null 2>&1; then
    repo="$cand"
    break
  fi
done

# A fresh /verify-done READY marker already certifies the tests (and more) in
# this checkout — the push that preceded this PR required it, and any edit
# since would have deleted it. Re-running the suite here would double the
# cost of every PR. The run below stays as the fallback when none exists.
if [ -n "$repo" ]; then
  git_dir=$(git -C "$repo" rev-parse --absolute-git-dir 2>/dev/null)
  ttl="${VERIFY_DONE_TTL_MINUTES:-120}"
  marker="$git_dir/verify-done-ok"
  if [ -n "$git_dir" ] && [ -f "$marker" ] \
    && [ -n "$(find "$marker" -mmin -"$ttl" 2>/dev/null)" ]; then
    # Trust the marker only when it certifies THIS commit — verify-done records
    # the verified HEAD as line 1. A marker left from an earlier commit falls
    # through to the tests below rather than certifying unverified work.
    marker_head=$(head -n1 "$marker" 2>/dev/null | tr -d '[:space:]')
    cur_head=$(git -C "$repo" rev-parse HEAD 2>/dev/null)
    if [ -n "$marker_head" ] && [ -n "$cur_head" ] && [ "$marker_head" = "$cur_head" ]; then
      exit 0
    fi
  fi
fi

# Nearest package.json walking up (stop at $HOME or /), from the resolved
# repo, then $PWD, then $CLAUDE_PROJECT_DIR.
find_pkg_dir() {
  d="$1"
  while :; do
    if [ -f "$d/package.json" ]; then printf '%s\n' "$d"; return 0; fi
    [ "$d" = "/" ] && break
    [ "$d" = "$HOME" ] && break
    d=$(dirname "$d")
  done
  return 1
}

pkg_dir=""
for cand in "$repo" "$PWD" "${CLAUDE_PROJECT_DIR:-}"; do
  [ -n "$cand" ] || continue
  [ -d "$cand" ] || continue
  if pkg_dir=$(find_pkg_dir "$cand"); then break; fi
  pkg_dir=""
done
[ -n "$pkg_dir" ] || exit 0

# No test script, or only the npm placeholder -> nothing to gate on.
test_script=$(jq -r '.scripts.test // ""' "$pkg_dir/package.json" 2>/dev/null)
[ -n "$test_script" ] || exit 0
case "$test_script" in
  *"no test specified"*) exit 0 ;;
esac

# Package manager from the nearest lockfile, walking up (stop at $HOME or /).
pm="npm"
d="$pkg_dir"
while :; do
  if [ -f "$d/bun.lock" ] || [ -f "$d/bun.lockb" ]; then pm="bun"; break; fi
  if [ -f "$d/pnpm-lock.yaml" ]; then pm="pnpm"; break; fi
  if [ -f "$d/yarn.lock" ]; then pm="yarn"; break; fi
  [ "$d" = "/" ] && break
  [ "$d" = "$HOME" ] && break
  d=$(dirname "$d")
done

# Bound the suite inside the hook, below the harness timeout wired in
# settings.json. Being killed by the harness discards this gate's exit code, so a
# slow suite could let the PR open unchecked; timing out HERE means the gate still
# gets to decide, and it decides to block. The suite runs in its own process
# group, killed whole on timeout, and writes to a file rather than a pipe: a
# test worker left behind would otherwise hold a captured pipe open and keep
# this hook waiting long after the alarm fired.
test_timeout="${PR_TEST_GATE_TIMEOUT:-420}"
log=$(mktemp "${TMPDIR:-/tmp}/pr-test-gate.XXXXXX") || log=/dev/null
# shellcheck disable=SC2016
(cd "$pkg_dir" && CI=true perl -e '
  my $t = shift @ARGV;
  my $pid = fork() // exit 1;
  if ($pid == 0) { setpgrp(0, 0); exec @ARGV or exit 127; }
  $SIG{ALRM} = sub { kill "TERM", -$pid; select(undef, undef, undef, 0.5); kill "KILL", -$pid; exit 142; };
  alarm $t;
  waitpid($pid, 0);
  exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
' "$test_timeout" "$pm" run test) >"$log" 2>&1
rc=$?
out=$(cat "$log" 2>/dev/null)
[ "$log" = /dev/null ] || rm -f "$log"
if [ "$rc" -ne 0 ]; then
  "$(dirname "$0")/record-gate-block.sh" "pre-pr-test-gate" "$payload" 2>/dev/null || true
  {
    if [ "$rc" -eq 142 ]; then
      echo "Blocked: tests did not finish within ${test_timeout}s, so they cannot vouch for this PR."
    else
      echo "Blocked: tests must pass before opening a PR."
    fi
    echo "Command: CI=true $pm run test (run in $pkg_dir)"
    echo ""
    printf '%s\n' "$out" | tail -n 40
    echo ""
    echo "Fix the failing tests, then create the PR again."
    echo "Prefer /verify-done: a READY verdict records a marker this gate trusts, so tests are not re-run here."
    echo "Bypass (human-only): '!'-prefix the command, or export SKIP_PR_TEST_GATE=1 in your shell."
  } >&2
  exit 2
fi

exit 0
