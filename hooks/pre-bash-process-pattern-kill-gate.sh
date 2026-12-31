#!/usr/bin/env bash
# PreToolUse (Bash): BLOCK stopping processes by pattern instead of by pid.
#
# `pkill -f next`, `killall node` and `pgrep -f vite | xargs kill` signal every
# process whose name or argv matches: other projects' dev servers, other ports,
# work nobody asked to stop. They report the same success either way, so the
# damage shows up later, as someone else's server gone. The fix is to resolve
# the port to a pid (`lsof -nP -iTCP:<port> -sTCP:LISTEN`), signal that pid,
# then confirm what still listens.
#
# Fires when, in command position (start of a line, or after ; && || | ( $( or a
# backtick, past sudo/xargs/env/nohup/time/command/exec and their flags):
#   - the command is pkill or killall, or
#   - pgrep and kill both appear, which is the same pattern kill in two steps.
# A word that only mentions them (echo, grep, man, a commit message) is not in
# command position and passes. Single-quoted text and here-document bodies are
# data and are ignored, except a quoted command word and the script of `sh -c`;
# double-quoted text is read with its quotes removed, so `kill "$(pgrep -f x)"` is
# caught.
# Known gap: a `;` or `|` inside double quotes is read as a separator, so a
# quoted string that itself spells a pattern kill can be blocked.
#
# Wiring: the block needs the hook's exit status, so settings.json runs it with
# `exec "$HOOK"`, not `"$HOOK" || true`.
#
# Bypass (human-only): SKIP_PROCESS_PATTERN_KILL_GATE=1.

set -u

[ -n "${SKIP_PROCESS_PATTERN_KILL_GATE:-}" ] && exit 0

payload=$(cat 2>/dev/null) || exit 0

# Runs on every Bash call, so bail on the cheap builtin before spending a jq.
case "$payload" in
  *pkill* | *killall* | *pgrep*) : ;;
  *) exit 0 ;;
esac

command -v jq >/dev/null 2>&1 || exit 0
cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# shellcheck source=hooks/gh-cmd-lib.sh
. "$(dirname "$0")/gh-cmd-lib.sh"
cmd=$(gh_cmd_unquote "$cmd")

# Prints the command word of every simple command, one per line.
command_words() {
  printf '%s\n' "$1" | awk -v q="'" '
    BEGIN { hdre = "<<-?[ \t]*[\"" q "]?[A-Za-z_][A-Za-z0-9_]*"; sq = q "[^" q "]*" q }
    # Here-document bodies are data: skip from the line after `<<DELIM` to DELIM.
    hd != "" { if ($0 ~ "^[ \t]*" hd "[ \t]*$") hd = ""; next }
    {
      line = $0
      if (match(line, hdre)) {
        d = substr(line, RSTART, RLENGTH); gsub(/[^A-Za-z0-9_]/, "", d); hd = d
      }
      gsub(sq, " ", line)
      gsub(/"/, "", line)
      gsub(/\$\(|`|&&|\|\||[;|(&]/, "\n", line)
      print line
    }
  ' | awk '
    {
      n = split($0, w, /[ \t]+/); i = 1
      while (i <= n && w[i] == "") i++
      while (i <= n && (w[i] ~ /^(sudo|xargs|env|nohup|time|command|exec)$/ || w[i] ~ /^-/ || w[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/)) i++
      if (i <= n) print w[i]
    }
  '
}

words=$(command_words "$cmd")

hit=""
if printf '%s\n' "$words" | grep -qxE 'pkill|killall'; then
  hit=$(printf '%s\n' "$words" | grep -m1 -xE 'pkill|killall')
elif printf '%s\n' "$words" | grep -qx 'pgrep' && printf '%s\n' "$words" | grep -qx 'kill'; then
  hit="pgrep + kill"
fi
[ -n "$hit" ] || exit 0

{
  echo "Blocked: \`$hit\` stops every process that matches a pattern, not the one you mean."
  echo "Other projects' servers and work nobody asked to stop match too, and the command"
  echo "reports success either way. Stop a process by pid instead:"
  echo "  lsof -nP -iTCP:<port> -sTCP:LISTEN   # find the pid that owns the port"
  echo "  kill <pid>                            # then confirm what still listens"
  echo "Bypass (human-only): SKIP_PROCESS_PATTERN_KILL_GATE=1."
} >&2
exit 2
