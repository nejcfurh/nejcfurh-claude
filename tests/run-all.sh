#!/usr/bin/env bash
# Run every test suite in this directory — several at once — and exit non-zero
# if any suite fails. Suites are hermetic (mktemp fixtures, env-var
# overrides for any shared state), so parallelism only changes wall-clock.
# Output is buffered per suite and printed in stable alphabetical order, so
# logs read identically to a serial runner.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# A gate bypass exported in the developer's shell silently inverts every
# assertion that a gate blocks: the hook exits 0 on its first line and the
# suite reports the gate as broken. Clear all of them so the suites test the
# hooks rather than the ambient environment — the cases that exercise a bypass
# set it themselves, per invocation, and are unaffected. The list is read from
# the hooks and scripts, so a new gate's bypass is cleared without an edit here.
# shellcheck disable=SC2046 # one variable name per word is the intent
unset $(grep -ohE 'SKIP_[A-Z0-9_]+' "$SCRIPT_DIR"/../hooks/*.sh "$SCRIPT_DIR"/../scripts/*.sh | sort -u)

# Run suites from a throwaway cwd, never from inside the real repo: if a
# suite's mktemp fails and leaves a path variable empty, its `git -C ""` /
# `cd ""` commands fall through to the cwd — from here that is a non-repo
# and git errors out, instead of committing test fixtures into this repo.
SAFE_CWD=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX") || {
  echo "FATAL: cannot create temp directories — refusing to run suites." >&2
  exit 1
}
LOG_DIR=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-logs.XXXXXX") || {
  echo "FATAL: cannot create temp directories — refusing to run suites." >&2
  exit 1
}
trap 'rm -rf "$LOG_DIR"; rmdir "$SAFE_CWD" 2>/dev/null' EXIT
cd "$SAFE_CWD" || exit 1

# Suites that drive a blocking gate with a session id would otherwise append to
# the real gate-block tallies and to the history /retro reads as real friction.
export GATE_BLOCK_STATE_DIR="$LOG_DIR/gate-blocks"
export GATE_BLOCK_HISTORY_FILE="$LOG_DIR/gate-block-history.tsv"

# Arguments name a subset of suites (path or basename) — /verify-done's scoped
# mode passes the suites related to the changed files. No arguments: all.
if [ $# -gt 0 ]; then
  suites=()
  for arg in "$@"; do
    suite="$SCRIPT_DIR/$(basename "$arg")"
    if [ ! -f "$suite" ]; then
      echo "FATAL: no such suite: $arg" >&2
      exit 1
    fi
    suites+=("$suite")
  done
else
  suites=("$SCRIPT_DIR"/*.test.sh)
fi
names=()
for suite in "${suites[@]}"; do
  names+=("$(basename "$suite")")
done

# At most $RUN_ALL_JOBS suites at once (default 8; 0 = all at once). All suites
# started together cost ~60% more CPU than run one by one, almost all of it
# kernel time from process-spawn contention, and finish no sooner.
jobs="${RUN_ALL_JOBS:-8}"
case "$jobs" in
  "" | *[!0-9]*) echo "FATAL: RUN_ALL_JOBS must be a whole number, got: $jobs" >&2; exit 1 ;;
  0) jobs=${#suites[@]} ;;
esac
# xargs -P, not `wait -n`: macOS ships bash 3.2.
# shellcheck disable=SC2016 # $1/$2 belong to the inner bash -c
printf '%s\0' "${suites[@]}" | xargs -0 -n 1 -P "$jobs" bash -c '
  name=$(basename "$2")
  bash "$2" >"$1/$name.out" 2>&1 || : >"$1/$name.failed"
' run-suite "$LOG_DIR"

# Exit 0 alone does not show that a suite checked anything: an early exit or an
# empty case list is green too. Evidence is a "PASS: …" line or a non-zero
# count, "[name: ]N passed, N failed" or "passed: N, failed: N".
check_ran_re='^(PASS: |([^ ]+: )?[1-9][0-9]* passed, [0-9]+ failed|passed: [1-9][0-9]*, failed: [0-9]+)'

failed=0
for name in "${names[@]}"; do
  [ -f "$LOG_DIR/$name.out" ] || : >"$LOG_DIR/$name.failed"
  if [ ! -f "$LOG_DIR/$name.failed" ] && ! grep -qE "$check_ran_re" "$LOG_DIR/$name.out"; then
    printf '\n=== VACUOUS %s: passed, but its output shows no checks ran\n' "$name" >>"$LOG_DIR/$name.out"
    : >"$LOG_DIR/$name.failed"
  fi
  [ -f "$LOG_DIR/$name.failed" ] && failed=1
done

i=0
for suite in "${suites[@]}"; do
  echo "=== ${names[$i]}"
  cat "$LOG_DIR/${names[$i]}.out"
  echo ""
  i=$((i + 1))
done

if [ "$failed" -eq 0 ]; then
  echo "All suites passed."
else
  echo "Some suites FAILED:"
  for name in "${names[@]}"; do
    [ -f "$LOG_DIR/$name.failed" ] && echo "  - $name"
  done
fi
exit "$failed"
