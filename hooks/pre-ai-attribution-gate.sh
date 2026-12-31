#!/usr/bin/env bash
# PreToolUse (Bash, via gh-gate-dispatch.sh): block AI attribution in the text a
# gh command publishes — PR and issue titles, bodies, comments, reviews — the
# command line and any body file it names.
# PreToolUse (a tool that sends or drafts a message or comment): the same check
# over every string in the tool input.
#
# Commits are covered by pre-commit-coauthor-gate.sh. Harnesses append the same
# footer to PR descriptions and comments by default, and nothing stopped it there.
# Only attribution to an AI counts: a human co-author trailer and prose that
# mentions Claude pass.
#
# Bypass: set SKIP_AI_ATTRIBUTION_GATE to any non-empty value.

set -u

[ -n "${SKIP_AI_ATTRIBUTION_GATE:-}" ] && exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

command -v jq >/dev/null 2>&1 || exit 0
command -v perl >/dev/null 2>&1 || exit 0

tool=$(printf '%s' "$payload" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0

# attributed <text>: exit 0 when the text carries an AI attribution trailer or footer.
attributed() {
  printf '%s' "$1" | perl -0777 -ne '
    exit 0 if /co-authored-by:[^\n]*\b(?:claude|anthropic)\b/i;
    exit 0 if /generated\s+(?:with|by)\s+\[?claude\b/i;
    exit 1;
  '
}

if [ "$tool" != "Bash" ]; then
  text=$(printf '%s' "$payload" | jq -r '[.tool_input | .. | strings] | join("\n")' 2>/dev/null) || exit 0
  attributed "$text" || exit 0
  "$(dirname "$0")/record-gate-block.sh" "pre-ai-attribution-gate" "$payload" 2>/dev/null || true
  jq -cn --arg r "This text carries an AI attribution (a Co-Authored-By trailer naming Claude or Anthropic, or a 'Generated with Claude' footer). This user publishes without AI attribution: remove it and send again. False positive? Set SKIP_AI_ATTRIBUTION_GATE=1 for the call." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
fi

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# A gh write must be a real command word, not text in a quoted span or heredoc.
# shellcheck source=hooks/gh-cmd-lib.sh
. "$(dirname "$0")/gh-cmd-lib.sh"
gh_cmd_strip_literals "$cmd" \
  | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }' \
  | grep -Eq '^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*gh[[:space:]]+((pr|issue)[[:space:]]+(create|edit|comment|review)|release[[:space:]]+(create|edit)|api)([[:space:]]|$)' \
  || exit 0

dir=$(gh_cmd_cd_target "$cmd")
text="$cmd"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "$f" in
    /*) : ;;
    *) [ -n "$dir" ] && f="$dir/$f" ;;
  esac
  [ -f "$f" ] && [ -r "$f" ] && text="$text
$(cat "$f" 2>/dev/null)"
done <<EOF
$(gh_cmd_body_files "$cmd")
EOF

attributed "$text" || exit 0

"$(dirname "$0")/record-gate-block.sh" "pre-ai-attribution-gate" "$payload" 2>/dev/null || true
cat >&2 <<'MSG'
BLOCKED: AI attribution in text this gh command publishes.

This user publishes PRs, issues and comments without AI attribution: no
Co-Authored-By trailer naming Claude or Anthropic, no "Generated with Claude"
footer, in the title, the body or the body file. Remove it and retry.
Bypass (human-only): the user runs the command in their own Terminal tab, or exports SKIP_AI_ATTRIBUTION_GATE=1.
MSG
exit 2
