#!/usr/bin/env bash
# PermissionDenied hook: tally each auto-mode classifier denial beside this
# repo's own gate blocks, so retro-nudge.sh and `/retro gates` see both.
# Only the session id goes to the helper: tool input can hold secrets, and a
# large one would overflow the argument list. Never fails, never prints.

set -u

command -v jq >/dev/null 2>&1 || exit 0
payload=$(jq -c '{session_id}' 2>/dev/null) || exit 0

"$(dirname "$0")/record-gate-block.sh" "auto-mode-denial" "$payload" >/dev/null 2>&1 || true
exit 0
