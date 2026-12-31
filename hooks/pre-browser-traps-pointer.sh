#!/usr/bin/env bash
# PreToolUse (built-in browser, Claude in Chrome, iOS Simulator): on the first
# such call of a session, point the model at the browser-checking traps in
# rules/tests.md and at the verify-frontend-change skill. That rule loads by path,
# for test files only, so a session that drives a browser without opening a test
# never sees it.
#
# Silent when the transcript shows the rule already loaded. The matcher in
# settings.json decides which tools count.
#
# Non-blocking and advisory, so no bypass: unwire it in settings.json to stop it.

set -u

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

session=$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null) || exit 0
[ -n "$session" ] || exit 0
# The session id becomes a filename — refuse anything that could escape the dir.
case "$session" in *[!A-Za-z0-9_-]*) exit 0 ;; esac

dir="${BROWSER_TRAPS_STATE_DIR:-$HOME/.claude/state/browser-traps}"
mkdir -p "$dir" 2>/dev/null || exit 0
# noclobber creates the marker or fails, so parallel first calls print once, and a
# state dir that cannot be written means silence, not a message on every call.
(set -C; : >"$dir/$session") 2>/dev/null || exit 0
# Opportunistic cleanup: forget sessions older than a week.
find "$dir" -type f -mtime +7 -delete 2>/dev/null

transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null) || transcript=""
if [ -n "$transcript" ] && [ -f "$transcript" ]; then
  # A path-loaded rule is recorded under "path", a Read call under "file_path".
  LC_ALL=C grep -qE '"(file_)?path":"[^"]*/rules/tests\.md"' "$transcript" 2>/dev/null && exit 0
fi

# shellcheck source=hooks/hook-output-lib.sh
. "$(dirname "$0")/hook-output-lib.sh"

hook_warn PreToolUse <<'MSG'
[browser-traps] First browser or simulator call of this session. If you are checking how an app behaves or looks, read these two files before the next call: ~/.claude/rules/tests.md (why a driven browser reports false passes and false failures) and ~/.claude/skills/verify-frontend-change/SKILL.md (the steps for checking a UI change). Skip them if you are only reading web pages. This message appears once.
MSG
exit 0
