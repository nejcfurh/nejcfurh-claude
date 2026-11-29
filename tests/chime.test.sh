#!/usr/bin/env bash
# Regression tests for scripts/chime.sh — a completion sound that stays quiet
# while the app showing the session is already frontmost. osascript and afplay
# are stubbed: osascript answers the frontmost-app query with $FRONT, afplay logs.
# Run: bash chime.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../scripts/chime.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/chime-test.XXXXXX") || exit 1
cd "$WORK" || exit 1
mkdir bin
printf '#!/bin/sh\nprintf "%%s\\n" "$FRONT"\n' >bin/osascript
printf '#!/bin/sh\necho "afplay $*" >>"$LOG"\n' >bin/afplay
chmod +x bin/osascript bin/afplay
export PATH="$WORK/bin:$PATH"
: >sound.aiff
export CLAUDE_CHIME_SOUND="$WORK/sound.aiff"

pass=0
fail=0

run() { # run <name> <frontmost app> <want: plays|quiet>
  local name="$1" got=quiet
  export FRONT="$2" LOG="$WORK/log.$RANDOM"
  bash "$SUT" >/dev/null 2>&1
  # afplay runs in the background; give it a moment either way, so a quiet
  # verdict is not just a race lost.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -s "$LOG" ] && { got=plays; break; }
    sleep 0.1
  done
  if [ "$got" = "$3" ]; then
    echo "PASS: $name"
    pass=$((pass + 1))
  else
    echo "FAIL: $name — expected $3, got $got"
    fail=$((fail + 1))
  fi
}

run "the Claude desktop app frontmost stays quiet" Claude quiet
run "a terminal frontmost stays quiet" Ghostty quiet
run "an editor frontmost stays quiet" Cursor quiet
run "another app frontmost plays" Finder plays

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
