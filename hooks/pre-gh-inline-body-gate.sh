#!/usr/bin/env bash
# PreToolUse (Bash, via gh-gate-dispatch.sh): refuse a multi-line PR, issue or
# comment body passed inline with --body/-b.
#
# An inline multi-line body is a quoted span or a `$(cat <<EOF …)` substitution
# that the permission layer and the shell both have to parse. Backticks and `$`
# in markdown expand, quotes inside the prose end the span early, and the
# permission check can refuse the whole command. A body file has none of those
# failure modes: the text never passes through a shell.
#
# Single-line inline bodies pass: they are short enough to read in the command.
#
# Bypass: set SKIP_GH_INLINE_BODY_GATE to any non-empty value.

set -u

[ -n "${SKIP_GH_INLINE_BODY_GATE:-}" ] && exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

command -v jq >/dev/null 2>&1 || exit 0
command -v perl >/dev/null 2>&1 || exit 0

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# The gh command must be a real command word, not text inside a quoted span or
# a heredoc body (a PR body that describes this gate, a grep pattern).
# shellcheck source=hooks/gh-cmd-lib.sh
. "$(dirname "$0")/gh-cmd-lib.sh"
words=$(gh_cmd_strip_literals "$cmd")
printf '%s' "$words" \
  | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }' \
  | grep -Eq '^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*gh[[:space:]]+(pr|issue)[[:space:]]+(create|edit|comment|review)([[:space:]]|$)' \
  || exit 0

# Read the body argument from the raw command, starting at the gh invocation: the
# body itself is the quoted span or substitution the scrub above blanked. Exit 0
# when no inline body exists or it fits on one line.
# shellcheck disable=SC2016
printf '%s' "$cmd" | perl -0777 -ne '
  exit 1 unless /\bgh\s+(?:pr|issue)\s+(?:create|edit|comment|review)\b/g;
  my $rest = substr($_, pos($_));
  while ($rest =~ /(?:^|\s)(?:--body|-b)(?:=|\s+)/g) {
    my $arg = substr($rest, pos($rest));
    # A here-document inside a substitution is a multi-line body by definition,
    # whatever its parentheses do to a balance count.
    exit 0 if $arg =~ /^"?\$\(\s*cat\s*<</;
    if ($arg =~ /^("(?:[^"\\]|\\.)*"|\x27[^\x27]*\x27|\$\((?:[^()]++|\((?:[^()]++)*\))*\))/) {
      exit 0 if $1 =~ /\n/;
    }
  }
  exit 1;
' || exit 0

HELPER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/record-gate-block.sh"
[ -x "$HELPER" ] && "$HELPER" pre-gh-inline-body-gate "$payload" >/dev/null 2>&1

cat >&2 <<'MSG'
BLOCKED: multi-line body passed inline with --body/-b.

Inline multi-line bodies get mangled (backticks and $ expand, quotes in the prose
end the span) or refused by the permission check. Write the text to a file and
pass the file:

  gh pr create --title "<title>" --body-file <path>

Use the session scratchpad or $TMPDIR for <path>. Single-line --body values pass.
Bypass (human-only): the user runs the command in their own Terminal tab, or exports SKIP_GH_INLINE_BODY_GATE=1.
MSG

exit 2
