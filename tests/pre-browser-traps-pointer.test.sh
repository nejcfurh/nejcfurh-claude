#!/usr/bin/env bash
# Regression tests for hooks/pre-browser-traps-pointer.sh — the PreToolUse hook
# that points a session at the browser-checking traps on its first browser call.
#
# State goes to a temp dir through BROWSER_TRAPS_STATE_DIR. The tool names and the
# two transcript records are copied from real sessions, with the paths shortened.
# Run: bash pre-browser-traps-pointer.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/pre-browser-traps-pointer.sh"
SETTINGS="$SCRIPT_DIR/../settings.json"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/browser-traps.XXXXXX") || exit 1
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -r "$TMP"' EXIT
cd "$TMP" || exit 1
export BROWSER_TRAPS_STATE_DIR="$TMP/state"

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

payload() { # payload <session> <tool> [transcript]
  jq -cn --arg s "$1" --arg t "$2" --arg p "${3:-}" \
    '{session_id:$s, hook_event_name:"PreToolUse", tool_name:$t, transcript_path:$p, tool_input:{}}'
}

run() { # run <payload> — prints fire | silent | broken, plus the exit code
  out=$(printf '%s' "$1" | bash "$SUT" 2>"$TMP/err")
  rc=$?
  if [ -s "$TMP/err" ]; then
    echo "broken $rc"
  elif [ -z "$out" ]; then
    echo "silent $rc"
  elif printf '%s' "$out" | jq -e '
      .hookSpecificOutput.hookEventName == "PreToolUse"
      and (.hookSpecificOutput | has("permissionDecision") | not)
      and (.hookSpecificOutput.additionalContext
        | contains("rules/tests.md") and contains("verify-frontend-change/SKILL.md"))' >/dev/null 2>&1; then
    echo "fire $rc"
  else
    echo "broken $rc"
  fi
}

# --- once per session ---------------------------------------------------------
check "first browser call fires" "fire 0" "$(run "$(payload s1 mcp__Claude_Browser__preview_start)")"
check "second call in the session is silent" "silent 0" "$(run "$(payload s1 mcp__Claude_Browser__navigate)")"
check "another browser in the same session is silent" "silent 0" "$(run "$(payload s1 mcp__claude-in-chrome__navigate)")"
check "another session fires" "fire 0" "$(run "$(payload s2 mcp__Claude_Code_iOS_Simulator__control)")"

p=$(payload s-parallel mcp__Claude_Browser__computer)
for n in 1 2 3 4 5 6; do run "$p" >"$TMP/par.$n" & done
wait
check "six parallel first calls print once" "1" "$(cat "$TMP"/par.* | grep -c '^fire')"

# --- the rule is already loaded ----------------------------------------------
printf '%s\n' '{"type":"attachment","attachment":{"type":"nested_memory","path":"/u/config/rules/tests.md","content":{"path":"/u/config/rules/tests.md"}}}' >"$TMP/loaded.jsonl"
check "silent when the rule was loaded by path" "silent 0" "$(run "$(payload s3 mcp__Claude_Browser__navigate "$TMP/loaded.jsonl")")"
check "and stays silent on the next call" "silent 0" "$(run "$(payload s3 mcp__Claude_Browser__navigate)")"

printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/u/config/rules/tests.md"}}]}}' >"$TMP/read.jsonl"
check "silent when the rule was read" "silent 0" "$(run "$(payload s4 mcp__Claude_Browser__navigate "$TMP/read.jsonl")")"

printf '%s\n' '{"type":"attachment","attachment":{"type":"instructions","files":[{"path":"/u/config/CLAUDE.md","content":"pass against **both** versions (`tests.md`); see rules/tests.md"}]}}' >"$TMP/mention.jsonl"
check "fires when the rule is only mentioned" "fire 0" "$(run "$(payload s5 mcp__Claude_Browser__navigate "$TMP/mention.jsonl")")"
check "fires when the transcript is missing" "fire 0" "$(run "$(payload s6 mcp__Claude_Browser__navigate "$TMP/none.jsonl")")"

# --- hostile payloads: silent, exit 0, nothing on stderr ------------------------
check "empty input" "silent 0" "$(run '')"
check "not JSON" "silent 0" "$(run 'not json {')"
check "JSON null" "silent 0" "$(run 'null')"
check "a JSON array" "silent 0" "$(run '[1,2]')"
check "no session id" "silent 0" "$(run '{"tool_name":"mcp__Claude_Browser__navigate"}')"
check "session id is an object" "silent 0" "$(run '{"session_id":{"a":1}}')"
check "session id escapes the state dir" "silent 0" "$(run '{"session_id":"../../x"}')"
check "transcript path of the wrong type still fires" "fire 0" "$(run '{"session_id":"s7","transcript_path":{"a":1}}')"

mkdir -p "$TMP/ro" && chmod 500 "$TMP/ro"
if [ -w "$TMP/ro" ]; then
  echo "SKIP: running as a user the directory mode does not bind"
else
  check "unwritable state dir is silent" "silent 0" \
    "$(BROWSER_TRAPS_STATE_DIR="$TMP/ro" run "$(payload s8 mcp__Claude_Browser__navigate)")"
  check "unwritable parent is silent" "silent 0" \
    "$(BROWSER_TRAPS_STATE_DIR="$TMP/ro/deeper" run "$(payload s8 mcp__Claude_Browser__navigate)")"
fi

# --- registration -------------------------------------------------------------
matcher=$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("pre-browser-traps-pointer.sh"))) | .matcher' "$SETTINGS")
matched() { printf '%s\n' "$1" | grep -qE "^($matcher)\$" && echo yes || echo no; }
for tool in mcp__Claude_Browser__preview_start mcp__Claude_Browser__navigate mcp__Claude_Browser__tabs_context \
  mcp__Claude_Browser__browser_batch mcp__Claude_Browser__resize_window mcp__claude-in-chrome__tabs_context_mcp \
  mcp__claude-in-chrome__navigate mcp__Claude_Code_iOS_Simulator__control; do
  check "matcher takes $tool" "yes" "$(matched "$tool")"
done
for tool in Bash Read mcp__plugin_figma_figma__get_screenshot mcp__computer-use__app_screenshot \
  mcp__example-admin__preview_promotion; do
  check "matcher leaves $tool" "no" "$(matched "$tool")"
done

echo ""
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
