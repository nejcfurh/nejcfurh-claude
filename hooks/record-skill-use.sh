#!/usr/bin/env bash
# PostToolUse (matcher "Skill") and UserPromptExpansion hook: append one
# `date<TAB>skill<TAB>source` line per skill run to a history that is never
# pruned, so `/retro usage` can show which skills run and which never do.
# source is "model" when Claude chose the skill, "user" when it was typed as
# /name — a typed command bypasses the Skill tool and its PostToolUse event.
# Records names only, never arguments or prompt text. Never fails, never prints.

set -u

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

line=$(printf '%s' "$payload" | jq -r '
  if .hook_event_name == "PostToolUse" and .tool_name == "Skill" then
    [(.tool_input.skill // ""), "model"]
  elif .hook_event_name == "UserPromptExpansion" and .expansion_type == "slash_command" then
    [(.command_name // ""), "user"]
  else empty end
  | select(.[0] != "") | @tsv' 2>/dev/null) || exit 0
[ -n "$line" ] || exit 0

name=${line%%	*}
name=${name#/}
case "$name" in *[!A-Za-z0-9:_.-]*) exit 0 ;; esac

history="${SKILL_USE_HISTORY_FILE:-$HOME/.claude/state/skill-use-history.tsv}"
mkdir -p "$(dirname "$history")" 2>/dev/null &&
  printf '%s\t%s\t%s\n' "$(date +%Y-%m-%d)" "$name" "${line#*	}" >>"$history" 2>/dev/null

exit 0
