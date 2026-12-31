#!/usr/bin/env bash
# Regression tests for hooks/auto-mode-denial.sh — the tally of auto-mode
# classifier denials that retro-nudge.sh and /retro gates read.
# The hook must never fail or print, and must never store tool input.
# Run: bash auto-mode-denial.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
SUT="$REPO/hooks/auto-mode-denial.sh"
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

root=$(mktemp -d "${TMPDIR:-/tmp}/denial.XXXXXX") || exit 1
export GATE_BLOCK_STATE_DIR="$root/gate-blocks"
export GATE_BLOCK_HISTORY_FILE="$root/history.tsv"
today=$(date +%Y-%m-%d)

payload() { # payload <session-id> <command>
  jq -n --arg s "$1" --arg c "$2" '{session_id:$s, hook_event_name:"PermissionDenied",
    permission_mode:"auto", tool_name:"Bash", tool_input:{command:$c}, reason:"[reason-text]"}'
}
lines() { if [ -f "$1" ]; then wc -l <"$1" | tr -d ' '; else echo 0; fi; }

# --- a denial is recorded, by name only ----------------------------------------
out=$(payload sess-1 'curl -H "Authorization: made-up-token"' | bash "$SUT" 2>&1)
check "a denial exits 0" "0" "$?"
check "a denial prints nothing" "" "$out"
check "history line is date, tab, name" "$today	auto-mode-denial" "$(cat "$GATE_BLOCK_HISTORY_FILE" 2>/dev/null)"
check "the session tally gets the name" "auto-mode-denial" "$(cat "$GATE_BLOCK_STATE_DIR/sess-1" 2>/dev/null)"

# A Write payload can exceed the argument-list limit, which would lose the line.
big=$(head -c 3000000 /dev/zero | tr '\0' x)
printf '{"session_id":"sess-big","tool_input":{"content":"%s"}}' "$big" | bash "$SUT" 2>/dev/null
check "a multi-megabyte tool input is still recorded" "1" "$(lines "$GATE_BLOCK_STATE_DIR/sess-big")"

# --- the wiring in settings.json, run as the harness runs it -------------------
mkdir -p "$root/home" && ln -s "$REPO" "$root/home/.claude"
wired=$(jq -r '.hooks.PermissionDenied[]?.hooks[]?.command' "$REPO/settings.json")
payload sess-wired 'ls' | HOME="$root/home" bash -c "$wired" >/dev/null 2>&1
check "the command wired in settings.json records a denial" "1" "$(lines "$GATE_BLOCK_STATE_DIR/sess-wired")"

# --- the consumer: three denials reach the retro nudge -------------------------
for _ in 1 2 3; do payload sess-3 'ls' | bash "$SUT"; done
nudge=$(printf '{"session_id":"sess-3"}' | bash "$REPO/hooks/retro-nudge.sh" | jq -r '.systemMessage // empty')
case "$nudge" in *"auto-mode-denial x3"*) got=named ;; *) got="$nudge" ;; esac
check "retro-nudge names three denials in a session" "named" "$got"

# --- fails open ------------------------------------------------------------------
n=$(lines "$GATE_BLOCK_HISTORY_FILE")
rc=0
for bad in '' 'not json' '[]' '"text"' 'null' '{}' '{"session_id":null}' '{"session_id":["a"]}' '{"session_id":"../escape"}'; do
  out=$(printf '%s' "$bad" | bash "$SUT" 2>&1) || rc=1
  [ -z "$out" ] || rc=1
done
check "hostile payloads exit 0 and print nothing" "0" "$rc"
check "hostile payloads record nothing" "$n" "$(lines "$GATE_BLOCK_HISTORY_FILE")"

: >"$root/a-file"
out=$(payload sess-4 'ls' | GATE_BLOCK_STATE_DIR="$root/a-file/x" GATE_BLOCK_HISTORY_FILE="$root/a-file/y" bash "$SUT" 2>&1)
check "an unwritable state dir exits 0" "0" "$?"
check "an unwritable state dir prints nothing" "" "$out"

mkdir -p "$root/alone" && cp "$SUT" "$root/alone/" 2>/dev/null
out=$(payload sess-5 'ls' | bash "$root/alone/auto-mode-denial.sh" 2>&1)
check "a missing helper exits 0" "0" "$?"
check "a missing helper prints nothing" "" "$out"

rm -rf "$root"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
