#!/usr/bin/env bash
# Regression tests for hooks/record-skill-use.sh — the skill-use history that
# /retro usage reads. The hook must never fail or print: it runs after every
# Skill call and every typed slash command.
# Run: bash record-skill-use.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/record-skill-use.sh"
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1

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

today=$(date +%Y-%m-%d)
hist="$(mktemp -d "${TMPDIR:-/tmp}/skilluse.XXXXXX")/state/history.tsv"
export SKILL_USE_HISTORY_FILE="$hist"

run() { printf '%s' "$1" | bash "$SUT"; }
last() { tail -1 "$hist" 2>/dev/null; }
count() { if [ -f "$hist" ]; then wc -l <"$hist" | tr -d ' '; else echo 0; fi; }

out=$(run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"verify-done","args":"full"}}')
check "model-chosen skill is recorded" "$today	verify-done	model" "$(last)"
check "hook prints nothing" "" "$out"

run '{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"retro","command_args":"gates"}'
check "typed slash command is recorded as user" "$today	retro	user" "$(last)"

run '{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"/commit"}'
check "leading slash is stripped" "$today	commit	user" "$(last)"

run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"figma:figma-use"}}'
check "plugin-scoped name is kept" "$today	figma:figma-use	model" "$(last)"

n=$(count)
run '{"hook_event_name":"UserPromptExpansion","expansion_type":"mcp_prompt","command_name":"server-prompt"}'
run '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{}}'
run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"x; rm -rf /"}}'
run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"a\tb"}}'
run 'not json'
run ''
check "ignored and hostile inputs write nothing" "$n" "$(count)"

run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"verify-done","args":"secret-arg"}}'
if grep -q 'secret-arg' "$hist"; then
  check "arguments are never recorded" "absent" "present"
else
  check "arguments are never recorded" "absent" "absent"
fi

blocked="$(mktemp -d "${TMPDIR:-/tmp}/skilluse.XXXXXX")/file"
: >"$blocked"
SKILL_USE_HISTORY_FILE="$blocked/sub/h.tsv" run '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"x"}}'
check "unwritable history still exits 0" "0" "$?"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
