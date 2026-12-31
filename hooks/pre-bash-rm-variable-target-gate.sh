#!/usr/bin/env bash
# PreToolUse (Bash): BLOCK an `rm` whose target starts with a variable, holds
# two or more of them, and becomes "/" or a path directly under "/" when they
# are empty: rm "$S/$v", rm "$S/$w/node_modules", rm $OUT/$1.tar.
#
# Claude Code's own safety check stops that shape and waits for the user, even
# in auto mode, and no permission rule allows it. Blocking it here first gives
# the session the fix instead of the user a prompt. The gate advises and does
# not rewrite: auto mode can refuse a command a hook changed after review.
#
# The shape comes from twelve weeks of transcripts, not from the check's text,
# which describes more than it stops. All five targets of this shape there were
# stopped; `rm "$S/file"` and `rm "$(git rev-parse --git-dir)/x"` ran at once.
#
# Lets through: one expansion, a literal first component (/tmp/$a/$b), a value
# that cannot be empty (${S:?}, ${S:-x}), a target that stays two levels deep
# ($S/$v/a/b), and text that is data (single quotes, here-documents, comments).
# Known gaps: rm inside `sh -c '…'` or inside a $( … ), and rmdir.
#
# Wiring: the block needs the hook's exit status, so settings.json runs it with
# `exec "$HOOK"`, not `"$HOOK" || true`.
#
# Bypass (human-only): SKIP_RM_VARIABLE_TARGET_GATE=1.

set -u

[ -n "${SKIP_RM_VARIABLE_TARGET_GATE:-}" ] && exit 0

payload=$(cat 2>/dev/null) || exit 0

# Runs on every Bash call, so bail on the cheap builtin before spending a jq.
case "$payload" in
  *'rm '*'$'*) : ;;
  *) exit 0 ;;
esac

command -v jq >/dev/null 2>&1 || exit 0
cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# shellcheck source=hooks/git-cmd-lib.sh
. "$(dirname "$0")/git-cmd-lib.sh"

# Prints the first target the check would stop, as written. Each word is built
# twice: `raw` as typed, `val` with quotes resolved and every expansion that can
# be empty replaced by \002.
hit=$(git_cmd_scrub_heredocs "$cmd" | LC_ALL=C awk '
  # The index of the bracket that closes the one at p.
  function closing(p, lb, rb,   d, ch) {
    for (d = 0; p <= n; p++) {
      ch = substr(s, p, 1)
      if (ch == "\\") { p++; continue }
      if (ch == lb) d++
      else if (ch == rb && --d == 0) return p
    }
    return n
  }
  # Reads the expansion at i, appends to raw and val, and moves i to its end.
  function expand(   c2, e, body) {
    c2 = substr(s, i + 1, 1)
    if (c == "`") { e = index(substr(s, i + 1), "`"); e = e ? i + e : n }
    else if (c2 == "(") e = closing(i + 1, "(", ")")
    else if (c2 == "{") e = closing(i + 1, "{", "}")
    else if (match(substr(s, i + 1), /^([A-Za-z_][A-Za-z0-9_]*|[0-9@*])/)) e = i + RLENGTH
    else { raw = raw c; val = val c; return }
    body = substr(s, i, e - i + 1)
    raw = raw body
    val = val (body ~ /^\$\{[A-Za-z0-9_]+:[?=-][^}]/ || body ~ /^\$\{[A-Za-z0-9_]+:\?\}/ ? "x" : "\002")
    i = e
  }
  function flush(   rest, count) {
    if (!have) return
    if (cmdpos) {
      if (val ~ /^(do|then|else|elif|if|while|until|!|sudo|command|exec|env|time|nohup|xargs)$/ || val ~ /^[A-Za-z_][A-Za-z0-9_]*=/) ;
      else { inrm = (val ~ /^(\/usr)?(\/bin\/)?rm$/); cmdpos = 0 }
    } else if (inrm && !redir && val ~ /^\002/) {
      rest = val; count = gsub(/\002/, "", rest); gsub(/\/+/, "/", rest)
      if (count > 1 && rest ~ /^\/[^\/]*\/?$/ && !found) { print raw; found = 1 }
    }
    raw = ""; val = ""; have = 0; redir = 0
  }
  BEGIN { RS = "\001" }
  {
    s = $0; n = length(s); q = 0; cmdpos = 1
    for (i = 1; i <= n && !found; i++) {
      c = substr(s, i, 1)
      if (q == 1) { raw = raw c; if (c == "\047") q = 0; else val = val c; continue }
      if (c == "\\") {
        i++; c = substr(s, i, 1)
        if (c != "\n") { raw = raw "\\" c; val = val c; have = 1 }
        continue
      }
      if (c == "$" || c == "`") { have = 1; expand(); continue }
      if (c == "\"") { q = 2 - q; raw = raw c; have = 1; continue }
      if (q == 2) { raw = raw c; val = val c; continue }
      if (c == "\047") { q = 1; raw = raw c; have = 1; continue }
      if (c == "#" && !have) { while (i < n && substr(s, i + 1, 1) != "\n") i++; continue }
      if (c == " " || c == "\t") { flush(); continue }
      if (c == ">" || c == "<") { flush(); redir = 1; continue }
      if (c ~ /[\n;&|()]/ || (c ~ /[{}]/ && !have)) { flush(); cmdpos = 1; inrm = 0; redir = 0; continue }
      raw = raw c; val = val c; have = 1
    }
    flush()
  }
')
[ -n "$hit" ] || exit 0

"$(dirname "$0")/record-gate-block.sh" "pre-bash-rm-variable-target-gate" "$payload" 2>/dev/null || true
printf '%s\n' \
  "Blocked: the rm target  $hit  becomes \"/\" or a top-level path if its variables are" \
  "empty. Claude Code stops that shape and waits for the user, even in auto mode." \
  "Use the literal path: write each path out in full, one rm argument per path, instead" \
  "of building it from variables or a loop." \
  "Bypass (human-only): SKIP_RM_VARIABLE_TARGET_GATE=1." >&2
exit 2
