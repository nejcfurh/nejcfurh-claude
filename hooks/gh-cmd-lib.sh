#!/usr/bin/env bash
# Shared parsing for the gh gates. Sourced, never executed.
#
# Each gh gate used to carry its own copy of these, and the copies disagreed: one
# body-file extractor kept the quotes around a path, so a quoted body file was
# never scanned. One implementation, one test suite (tests/gh-cmd-lib.test.sh).

# gh_cmd_scrub_heredocs <command>: the command with every here-document body
# removed. A body is data, not commands. The line that opens the heredoc stays.
# A here-string (`<<<word`) opens nothing, so the lines after it stay too, and so
# does a shift inside arithmetic (`$(( 1 << n ))`). A body fed to a shell
# (`bash <<EOF`, `cat <<EOF | sh`) runs, so it stays as well. `<<-` ends at a
# tab-indented delimiter.
gh_cmd_scrub_heredocs() {
  printf '%s\n' "$1" | awk '
    # The line with every (( … )) span blanked, nested parentheses included.
    function blank_arith(s,   out, i, n, c, depth) {
      out = ""; depth = 0; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (depth == 0 && substr(s, i, 2) == "((") { depth = 2; out = out "  "; i++; continue }
        if (depth > 0) {
          if (c == "(") depth++
          else if (c == ")") depth--
          out = out " "
          continue
        }
        out = out c
      }
      return out
    }
    inhd {
      t = $0
      if (dash) sub(/^\t+/, "", t)
      if (t == term) inhd = 0
      next
    }
    {
      line = blank_arith($0)
      gsub(/<<</, "   ", line)
      if (match(line, /<<-?[[:space:]]*[\047"\\]?[A-Za-z_][A-Za-z0-9_]*[\047"]?/)) {
        term = substr(line, RSTART, RLENGTH)
        dash = (term ~ /^<<-/)
        sub(/^<<-?[[:space:]]*/, "", term)
        gsub(/[\047"\\]/, "", term)
        if (line !~ /(^|[^A-Za-z0-9_.\/-])(bash|sh|zsh|dash|ksh|eval|source)([^A-Za-z0-9_.-]|$)/) inhd = 1
      }
      print
    }
  '
}

# gh_cmd_strip_literals <command>: the command with heredoc bodies removed and
# every span that cannot run a command blanked: single-quoted spans, double-quoted
# spans with no `$` or backtick, and comments. What is left is the text the shell
# treats as command words, so `grep 'gh pr' file` no longer reads as a gh call
# while `x="$(gh pr view)"` still does. One left-to-right pass, as the shell reads
# it, so an apostrophe inside double quotes, after a backslash or in a comment
# opens no span. Spans may cross lines. Without perl the heredoc-scrubbed command
# is returned unchanged, which errs towards matching.
gh_cmd_strip_literals() {
  local scrubbed
  scrubbed=$(gh_cmd_scrub_heredocs "$1")
  if command -v perl >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    printf '%s' "$scrubbed" | perl -0pe '
      s{(\\.)|(\x27[^\x27]*\x27)|("(?:[^"\\]|\\.)*")|((?<![^\s;&|(])\#[^\n]*)}{
        my ($e, $q, $d) = ($1, $2, $3);
        defined $e ? $e : defined $q ? "\x27\x27" : defined $d ? ($d =~ /[\$`]/ ? $d : "\"\"") : ""
      }gsex' 2>/dev/null \
      || printf '%s' "$scrubbed"
  else
    printf '%s' "$scrubbed"
  fi
}

# gh_cmd_cd_target <command>: the directory a leading `cd <path>` moves to (any
# whitespace after `cd`; not `cd -- <path>`), or
# nothing. gh has no -C flag, so `cd <path> && gh …` is how a command names
# another checkout. A path holding an unexpanded variable cannot be resolved here.
# Parameter expansion rather than sed: BSD sed has no \| alternation in a basic
# regex, so the portable-looking version silently matched nothing.
gh_cmd_cd_target() {
  local t
  case "$1" in
    cd[[:space:]]*) ;;
    *) return 0 ;;
  esac
  t=${1#cd}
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
# names, with the quotes removed: `--body-file X` and `--body-file=X`, gh's short
# form `-F X`, `--notes-file X` (a release body), and `body=@X` (`-F`, `--field`,
# quoted or not). Any other word after `-F` or `--field` is listed too, as the
# gates always read it; a caller keeps only paths that exist. A quoted path may
# hold spaces, so read the result by line.
gh_cmd_body_files() {
  printf '%s\n' "$1" \
    | grep -oE -- "(--(body|notes)-file(=|[[:space:]]+)|(^|[[:space:]])(-F|--field)[[:space:]]+|(^|[[:space:]])[\"']?body=@)([^[:space:]\"';&|)]*(\"[^\"]+\"|'[^']+')|[^[:space:]\"';&|)]+)" \
    | sed -E -e 's/^[[:space:]]+//' -e 's/^--(body|notes)-file(=|[[:space:]]+)//' \
      -e 's/^(-F|--field)[[:space:]]+//' -e "s/^[\"']?body=@//" -e "s/^[\"']//" -e "s/[\"']\$//" \
    | grep -v -e '^$' -e '^-'
}
