#!/usr/bin/env bash
# Shared parsing for the gh gates. Sourced, never executed.
#
# Each gh gate used to carry its own copy of these, and the copies disagreed: one
# body-file extractor kept the quotes around a path, so a quoted body file was
# never scanned. One implementation, one test suite (tests/gh-cmd-lib.test.sh).

# gh_cmd_scrub_heredocs <command>: the command with every here-document body
# removed. A body is data, not commands. The line that opens the heredoc stays.
# A here-string (`<<<word`) opens nothing, so the lines after it stay too.
gh_cmd_scrub_heredocs() {
  printf '%s\n' "$1" | awk '
    inhd { if ($0 == term) inhd = 0; next }
    {
      line = $0
      gsub(/<<</, "   ", line)
      if (match(line, /<<-?[[:space:]]*[\047"]?[A-Za-z_][A-Za-z0-9_]*[\047"]?/)) {
        term = substr(line, RSTART, RLENGTH)
        sub(/^<<-?[[:space:]]*/, "", term)
        gsub(/[\047"]/, "", term)
        inhd = 1
      }
      print
    }
  '
}

# gh_cmd_strip_literals <command>: the command with heredoc bodies removed and
# every quoted span that cannot run a command blanked: single-quoted spans, and
# double-quoted spans with no `$` or backtick. What is left is the text the shell
# treats as command words, so `grep 'gh pr' file` no longer reads as a gh call
# while `x="$(gh pr view)"` still does. Spans may cross lines. Without perl the
# heredoc-scrubbed command is returned unchanged, which errs towards matching.
gh_cmd_strip_literals() {
  local scrubbed
  scrubbed=$(gh_cmd_scrub_heredocs "$1")
  if command -v perl >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    printf '%s' "$scrubbed" | perl -0pe 's/\x27[^\x27]*\x27/\x27\x27/g; s/"[^"\$`]*"/""/g' 2>/dev/null \
      || printf '%s' "$scrubbed"
  else
    printf '%s' "$scrubbed"
  fi
}

# gh_cmd_cd_target <command>: the directory a leading `cd <path>` moves to, or
# nothing. gh has no -C flag, so `cd <path> && gh …` is how a command names
# another checkout. A path holding an unexpanded variable cannot be resolved here.
# Parameter expansion rather than sed: BSD sed has no \| alternation in a basic
# regex, so the portable-looking version silently matched nothing.
gh_cmd_cd_target() {
  local t
  case "$1" in
    "cd "*) ;;
    *) return 0 ;;
  esac
  t=${1#cd }
  t=${t%%&&*}
  t=${t%%;*}
  t=${t%%$'\n'*}
  t="${t#"${t%%[![:space:]]*}"}"
  t="${t%"${t##*[![:space:]]}"}"
  t=${t#\"}
  t=${t%\"}
  t=${t#\'}
  t=${t%\'}
  case "$t" in *'$'*) return 0 ;; esac
  printf '%s' "$t"
}

# gh_cmd_body_files <command>: one path per line for every body file the command
# names (`--body-file X`, `--body-file=X`, `-F body=@X`, `--field body=@X`), with
# the quotes removed. A quoted path may hold spaces, so read the result by line.
gh_cmd_body_files() {
  printf '%s\n' "$1" \
    | grep -oE -- "(--body-file(=|[[:space:]]+)|(^|[[:space:]])[\"']?body=@)(\"[^\"]+\"|'[^']+'|[^[:space:]\"';&|)]+)" \
    | sed -E -e 's/^[[:space:]]+//' -e 's/^--body-file(=|[[:space:]]+)//' \
      -e "s/^[\"']?body=@//" -e "s/^[\"']//" -e "s/[\"']\$//"
}
