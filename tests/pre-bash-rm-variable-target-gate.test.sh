#!/usr/bin/env bash
# Regression tests for hooks/pre-bash-rm-variable-target-gate.sh. It BLOCKS an
# rm target that starts with a variable, holds two or more, and collapses to "/"
# or a top-level path when they are empty. The first group of each kind is the
# shape of a command Claude Code really stopped, or really ran at once, with the
# paths shortened. Nothing here runs an rm: each command is a payload on stdin.
#
# Exits non-zero when any case fails.
# Run: bash pre-bash-rm-variable-target-gate.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/pre-bash-rm-variable-target-gate.sh"

pass=0
fail=0

payload() {
  jq -n --arg cmd "$1" '{tool_input:{command:$cmd}}'
}

# blocks <name> <target the message must name> <command>
blocks() {
  err=$(payload "$3" | bash "$SUT" 2>&1 >/dev/null)
  rc=$?
  if [ "$rc" = "2" ] && [[ "$err" == *"  $2  "* ]] && [[ "$err" == *"literal path"* ]]; then
    echo "PASS: blocks — $1"
    pass=$((pass + 1))
  else
    echo "FAIL: blocks — $1 (exit $rc, stderr: $err)"
    fail=$((fail + 1))
  fi
}

# silent <name> <command> — expects exit 0 and no output
silent() {
  out=$(payload "$2" | bash "$SUT" 2>&1)
  rc=$?
  if [ "$rc" = "0" ] && [ -z "$out" ]; then
    echo "PASS: silent — $1"
    pass=$((pass + 1))
  else
    echo "FAIL: silent — $1 (exit $rc, output: $out)"
    fail=$((fail + 1))
  fi
}

# --- stopped by Claude Code in a past session ---------------------------------
blocks "loop over directories" '"$S/$v"' \
  'S=/tmp/s; for v in new old fatal; do rm -r "$S/$v" 2>/dev/null; done'
blocks "loop, one folder below" '"$S/$w/node_modules"' \
  $'cd /repo\nS=/tmp/s; for w in merged merged2; do rm "$S/$w/node_modules"; done'
blocks "loop, quoted base with a space" '"$D/$i/.w3007"' \
  'D="/Users/me/Application Support/notes"; for i in a b; do rm "$D/$i/.w3007"; done'
blocks "positional parameter in a function" '$SC/$1.tar' \
  $'SC=/tmp/s\nmk() { tar -xf $SC/$1.tar && rm $SC/$1.tar; }'

# --- the same shape, written another way --------------------------------------
blocks "braced names"             '${S}/${v}'        'rm -f ${S}/${v}'
blocks "separate quotes"          '"$S"/"$v"'        'rm -f "$S"/"$v"'
blocks "glob after two variables" '"$S/$v"*'         'rm -f "$S/$v"*'
blocks "variable then substitution" '"$S/$(date +%s)"' 'rm "$S/$(date +%s)"'
blocks "backtick substitution"    '$S/`date`'        'rm $S/`date`'
blocks "second target"            '"$S/$v"'          'rm -f /tmp/a.log "$S/$v"'
blocks "after &&"                 '"$S/$v"'          'ls && rm "$S/$v"'
blocks "through xargs and env"    '"$S/$v"'          'ls | xargs env A=1 rm "$S/$v"'

# --- ran at once in past sessions ---------------------------------------------
silent "one variable and a file"     'S=/tmp/s; rm -f $S/t5.log'
silent "one quoted variable and a folder" 'W=/tmp/w; rm "$W/node_modules"'
silent "several one-variable targets" 'L=/tmp/l; rm -f $L/5368.log $L/5335.log $L/5351.log'
silent "whole target is one variable" 't=$(mktemp); rm -f "$t"'
silent "one variable and a glob"     'S=/tmp/s; rm -f $S/f_*.png'
silent "one variable, two levels"    'rm $W/app/page.tsx'
silent "substitution and a file"     'rm -f "$(git rev-parse --git-dir)/verify-done-ok"'
silent "literal folder, loop variable inside" 'for n in a b; do rm -f app/dev/zz-probe-$n/page.tsx; done'
silent "guarded variable"            'rm -f "${S:?}"/*.png'
silent "literal path"                'rm -r /tmp/claude/scratch/old'

# --- must not be read as a target ---------------------------------------------
silent "both variables guarded"      'rm -r "${S:?}/${v:?}"'
silent "first variable guarded"      'rm -r "${S:?}/$v"'
silent "default value"               'rm -r "${S:-/tmp/s}/$v"'
silent "literal first component"     'rm -r "/tmp/$a/$b"'
silent "stays two levels deep"       'rm "$S/$v/dist/app.js"'
silent "single quotes"               $'rm \'$S/$v\''
silent "rm inside an echo"           'echo "rm $S/$v"'
silent "rm inside a commit message"  $'git commit -m \'fix: stop rm "$S/$v"\''
silent "rm as a search pattern"      'grep -rn "rm " "$S/$v"'
silent "heredoc body"                $'cat > x.sh <<\'EOS\'\nrm "$S/$v"\nEOS'
silent "comment"                     $'ls # rm "$S/$v"\npwd'
silent "output redirect"             'rm -f /tmp/a > "$S/$v"'
silent "next command after rm"       'rm -f /tmp/a; ls "$S/$v"'
silent "other command"               'cp -r "$S/$v" /tmp/x'

SKIP_RM_VARIABLE_TARGET_GATE=1 silent "bypass set" 'rm -r "$S/$v"'

# The gate records its block under its own name, which /retro gates reads.
state=$(mktemp -d "${TMPDIR:-/tmp}/hooktest.XXXXXX")
jq -n '{session_id:"s1", tool_input:{command:"rm \"$S/$v\""}}' \
  | GATE_BLOCK_STATE_DIR="$state" GATE_BLOCK_HISTORY_FILE="$state/history.tsv" bash "$SUT" 2>/dev/null
if grep -qx 'pre-bash-rm-variable-target-gate' "$state/s1" 2>/dev/null; then
  echo "PASS: block is recorded"
  pass=$((pass + 1))
else
  echo "FAIL: block is recorded"
  fail=$((fail + 1))
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
