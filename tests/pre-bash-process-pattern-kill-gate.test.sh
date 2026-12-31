#!/usr/bin/env bash
# Regression tests for hooks/pre-bash-process-pattern-kill-gate.sh. It BLOCKS
# pkill, killall and pgrep-into-kill in command position, and stays silent when
# the words are only mentioned (echo, grep, a commit message, a heredoc body) or
# when a process is stopped by pid.
#
# Exits non-zero when any case fails.
# Run: bash pre-bash-process-pattern-kill-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/pre-bash-process-pattern-kill-gate.sh"

pass=0
fail=0

payload() {
  jq -n --arg cmd "$1" '{tool_input:{command:$cmd}}'
}

# blocks <name> <command> — expects exit 2 and a message on stderr
blocks() {
  local err rc
  err=$(payload "$2" | bash "$SUT" 2>&1 >/dev/null)
  rc=$?
  if [ "$rc" = "2" ] && [ -n "$err" ]; then
    echo "PASS: blocks — $1"
    pass=$((pass + 1))
  else
    echo "FAIL: blocks — $1 (exit $rc, stderr ${#err} chars; expected exit 2 with a message)"
    fail=$((fail + 1))
  fi
}

# silent <name> <command> — expects exit 0 and no output
silent() {
  local out rc
  out=$(payload "$2" | bash "$SUT" 2>&1)
  rc=$?
  if [ "$rc" = "0" ] && [ -z "$out" ]; then
    echo "PASS: silent — $1"
    pass=$((pass + 1))
  else
    echo "FAIL: silent — $1 (exit $rc, output ${#out} chars; expected exit 0 and no output)"
    fail=$((fail + 1))
  fi
}

blocks "pkill -f"                'pkill -f next'
blocks "pkill by name"           'pkill node'
blocks "killall"                 'killall node'
blocks "sudo pkill"              'sudo pkill -f vite'
blocks "pkill after &&"          'cd app && pkill -f "next dev"'
blocks "pkill after ;"           'echo stopping; pkill -f metro'
blocks "pkill on a later line"   $'echo stopping\npkill -f metro'
blocks "pgrep piped to xargs kill" 'pgrep -f vite | xargs kill'
blocks "xargs -r kill"           'pgrep -f vite | xargs -r kill -9'
blocks "kill of pgrep substitution" 'kill $(pgrep -f next)'
blocks "kill of quoted pgrep substitution" 'kill "$(pgrep -f next)"'
blocks "kill of backtick pgrep"  'kill -9 `pgrep node`'

blocks "single-quoted pkill"     "'pkill' -f next"
blocks "script of bash -c"       "bash -c 'pkill -f next'"
blocks "double-quoted script of sh -c" 'sh -c "cd app; pkill -f next"'
blocks "script of bash -lc"      "bash -lc 'killall node'"

silent "kill by pid"             'kill 1234'
silent "lsof by port"            'lsof -nP -iTCP:3000 -sTCP:LISTEN'
silent "pgrep alone"             'pgrep -f vite'
silent "echo mentions pkill"     'echo "use pkill -f with care"'
silent "grep for pkill"          'grep -n pkill hooks/*.sh'
silent "single-quoted mention"   "git commit -m 'stop using pkill'"
silent "double-quoted mention"   'git commit -m "stop using pkill -f"'
silent "man page"                'man killall'
silent "heredoc body"            $'git commit -F - <<\'EOF\'\nfeat: block pkill -f and killall\n\npkill node\nEOF'
silent "single-quoted search text" "grep -rn 'pkill' hooks"
silent "unrelated command"       'ls -la'

SKIP_PROCESS_PATTERN_KILL_GATE=1 silent "bypass set" 'pkill -f next'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
