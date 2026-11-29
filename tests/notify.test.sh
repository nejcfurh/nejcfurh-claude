#!/usr/bin/env bash
# Regression tests for scripts/notify.sh — a macOS notification that stays quiet
# while the app showing the session is already frontmost. osascript is stubbed:
# it answers the frontmost-app query with $FRONT and logs any notification.
# Run: bash notify.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../scripts/notify.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/notify-test.XXXXXX") || exit 1
cd "$WORK" || exit 1
mkdir bin
cat >bin/osascript <<'STUB'
#!/bin/sh
case "$*" in
  *frontmost*) printf '%s\n' "$FRONT" ;;
  *) echo "notify $*" >>"$LOG" ;;
esac
STUB
chmod +x bin/osascript
export PATH="$WORK/bin:$PATH"

pass=0
fail=0

run() { # run <name> <frontmost app> <want: notifies|quiet> [message]
  local name="$1" got
  export FRONT="$2" LOG="$WORK/log.$RANDOM"
  bash "$SUT" "${4-done}" >/dev/null 2>&1
  if [ -s "$LOG" ]; then got=notifies; else got=quiet; fi
  if [ "$got" = "$3" ]; then
    echo "PASS: $name"
    pass=$((pass + 1))
  else
    echo "FAIL: $name — expected $3, got $got"
    fail=$((fail + 1))
  fi
}

run "the Claude desktop app frontmost stays quiet" Claude quiet
run "a terminal frontmost stays quiet" iTerm2 quiet
run "an editor frontmost stays quiet" Code quiet
run "another app frontmost notifies" Safari notifies
run "an app whose name only starts with Claude notifies" "Claude Helper" notifies
run "an empty message never notifies" Safari quiet ""

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
