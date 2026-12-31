#!/usr/bin/env bash
# Append one papercut — friction an agent hit in a tool, gate, skill or rule —
# to a history that /retro usage reads. Called by the log-papercut skill.
# Usage: log-papercut.sh <component> <tried> <expected> <happened> <fix>
# Tabs and newlines in fields become spaces; each field is cut to 300 chars.
# Prints the line it wrote, so the caller can see what was recorded.

set -u

if [ "$#" -ne 5 ]; then
  echo "usage: log-papercut.sh <component> <tried> <expected> <happened> <fix>" >&2
  exit 2
fi

clean() { printf '%s' "$1" | tr '\t\r\n' '   ' | cut -c1-300; }

line="$(date +%Y-%m-%d)"
for field in "$@"; do
  value=$(clean "$field")
  if [ -z "${value// /}" ]; then
    echo "log-papercut.sh: every field needs text" >&2
    exit 2
  fi
  line="$line	$value"
done

history="${PAPERCUT_HISTORY_FILE:-$HOME/.claude/state/papercuts.tsv}"
if ! { mkdir -p "$(dirname "$history")" && printf '%s\n' "$line" >>"$history"; }; then
  echo "log-papercut.sh: not logged, cannot write $history. If this ran in the command sandbox, run the same command again with the sandbox off." >&2
  exit 1
fi
printf 'logged: %s\n' "$line"
