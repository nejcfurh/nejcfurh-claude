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

# gh_cmd_unquote <command> [blank|inline]: the command as the shell runs it, for a gate
# that looks for a word a quote can hide. A quoted span that is one plain word loses
# its quotes, so `git "pull"` reads as `git pull` and `-m"x"` as `-mx`; every other
# span stays quoted, or is emptied with `blank`. A command that a span or a heredoc
# runs is written out on lines of its own ahead of the text: `$(…)` and a backtick
# span, in double quotes or not, the script of `sh -c`, a body fed to a shell.
# Other heredoc bodies and comments go, and backslash-continued lines are
# joined. With `inline` a command that a span runs is written as a `( … )` group at
# the end of the simple command holding it, for a reader that tracks `cd`, and
# continued lines stay. One left-to-right pass, as the shell reads it, so an
# apostrophe inside double quotes, after a backslash or in a comment opens no span.
# Without perl it falls back to the heredoc scrub, with the quoted spans deleted
# for `blank`.
gh_cmd_unquote() {
  # shellcheck disable=SC2016
  printf '%s' "$1" | perl -0777 -e '
    my $mode = shift;
    my $blank = $mode eq "blank";
    my $inline = $mode eq "inline";
    my $defs = qr/(?(DEFINE)
      (?<hd>  (?<!<)<<(?!<)-?[ \t]*(?:\x27(?<w>[^\x27\n]+)\x27|"(?<w>[^"\n]+)"|\\?(?<w>\w[\w.-]*))[^\n]*\n(?:[^\n]*\n)*?\t*\k<w>(?=\n|\)|\z) )
      (?<sq>  \x27[^\x27]*+\x27 )
      (?<bt>  `(?:[^`\\]++|\\.)*+` )
      (?<sub> \$\((?!\() (?&in) \) )
      (?<in>  (?: [^()\x27"`\\\$<]++ | (?&hd) | \\. | (?&sq) | (?&dq) | (?&bt) | \( (?&in) \) | [\$<] )*+ )
      (?<dq>  "(?: [^"\\\$`]++ | \\. | (?&sub) | (?&bt) | [\$`] )*+" )
    )/xs;
    # The commands that double-quoted text runs.
    sub runs {
      my ($t, @run) = @_;
      while ($t =~ /\G(?:[^\\\$`]++|\\.|(?<S>(?&sub))|(?<B>(?&bt))|.)$defs/gs) {
        if (defined $+{S}) { push @run, substr($+{S}, 2, -1) }
        elsif (defined $+{B}) { push @run, substr($+{B}, 1, -1) }
      }
      return @run;
    }
    sub unquote {
      my ($t) = @_;
      my ($out, @run) = ("");
      # A shift inside (( … )) opens no heredoc: split it here, rejoin it on output.
      1 while $t =~ s/(\(\((?:[^()<\n]|<(?!<)|\([^()\n]*\))*)<<(?=[^\n]*\)\))/$1<\0</g;
      my $groups = sub { join("", map { "\n(" . unquote($_) . "\n)\n" } splice @run) };
      while ($t =~ /\G(?:(?<H>(?&hd))|(?<J>\\\n)|(?<C>(?<![^\s;&|(])\#[^\n]*)|(?<Q>(?&sq)|(?&dq))|(?<U>(?&sub)|(?&bt))|(?<O>\\.|[^\\\x27"<\#\$`]++|.))$defs/gsx) {
        my ($h, $j, $q, $u, $o) = @+{qw(H J Q U O)};
        if (defined $h) {
          my $after = substr($t, pos $t);
          my ($quoted, $rest, $body) = $h =~ /^<<-?[ \t]*(?|(\x27)[^\x27]+\x27|(")[^"]+"|(\\?)\w[\w.-]*)([^\n]*)\n(.*?)[^\n]*\z/s;
          my ($line) = $out =~ /([^\n]*)\z/;
          if ("$line $rest" =~ /(?:^|[^\w.\/-])(?:bash|sh|zsh|dash|ksh|source)(?:[^\w.-]|$)/) { push @run, $body }
          elsif ($quoted eq "") { push @run, runs($body) }
          $t = $rest . $after;
          pos($t) = 0;
        }
        elsif (defined $j) { $out .= $inline ? $j : " " }
        elsif (defined $o) {
          $o =~ s/(?<![<>])(?=[;|\n()]|&(?!>))/$groups->()/e if $inline && @run && $o !~ /^\\/;
          $out .= $o;
        }
        elsif (defined $u && $inline) { $out .= "\$(" . join("", map { unquote($_) } runs($u)) . ")" }
        elsif (defined $u) {
          push @run, runs($u);
          $out .= $blank ? "\$()" : $u;
        }
        elsif (defined $q) {
          my $body = substr($q, 1, -1);
          my $double = $q =~ /^"/;
          if ($body =~ /^[\w.\/=:\@%+,~^-]+$/) { $out .= $body; next }
          if (substr($out, -80) =~ /(?:^|[\s;&|(\/])(?:ba|z|da|k)?sh(?:\s+-\w+)*\s+-\w*c\s+$/) {
            $body =~ s/\\(["\\\$`])/$1/g if $double;
            push @run, $body;
          }
          elsif ($double) {
            push @run, runs($body);
            # Quotes inside a substitution do not end the span around it.
            $q =~ s/(\\.)|((?&sub)|(?&bt))$defs/my ($e, $s) = ($1, $2); $s =~ s{([\\"])}{\\$1}g if defined $s; $e \/\/ $s/gse if $inline;
          }
          $out .= $blank ? $double ? "\"\"" : "\x27\x27" : $q;
        }
      }
      return $out . $groups->() if $inline;
      return join("", map { unquote($_) . "\n;\n" } @run) . $out;
    }
    print unquote(scalar <STDIN>) =~ s/<\0</<</gr;
  ' "${2:-}" 2>/dev/null && return 0
  if [ "${2:-}" = blank ]; then
    gh_cmd_scrub_heredocs "$1" | tr '\n' ' ' | sed -e "s/'[^']*'//g" -e 's/"[^"]*"//g'
  else
    gh_cmd_scrub_heredocs "$1"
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
