#!/usr/bin/env bash
# Shared pattern source for the leak gates, so the outbound path and the commit
# path cannot drift apart on what counts as identifying.
#
# Two classes:
#   ticket-key       built in: an identifier shaped as letters-hyphen-digits, which names an
#                    engagement whoever owns it, so it needs no configuration
#   private-pattern  one regex per line in $CLAUDE_LEAK_PATTERNS, else
#                    $HOME/.claude/leak-patterns — the names being protected cannot
#                    themselves live in a shared repo, so the list never does
#
# Matched text is never returned, only the class. Echoing it into a transcript or a
# block message is the same disclosure the gates exist to prevent.

leak_patterns_file() {
  printf '%s' "${CLAUDE_LEAK_PATTERNS:-$HOME/.claude/leak-patterns}"
}

# Structural or generic path segments. These carry no engagement identity and would
# blanket-block ordinary prose, so they never become terms.
LEAK_STOPWORDS="users home desktop documents docs development develop dev private projects project
library application support scratch workspaces workspace src code repo repos tmp temp var
app apps web site sites api backend frontend mobile ios android server client public main
test tests spec dist build node modules claude anthropic github gitlab com org net www
plugins plugin studio design designs config configs hooks rules skills skill agents notes review
data assets images static shared common core utils lib libs bin scripts script cwd local video videos"

# leak_self_terms <repo-root> — the guarded repo's own identity: the segments of its
# origin owner/name and of its main checkout's folder name. The project list holds
# that repo too, so without this a guarded repo cannot commit its own public name.
#
# The main checkout is read through the common git dir, so a worktree resolves to
# the same identity. A worktree's own folder name is NOT excluded: it is chosen
# freely, and one named after a client would otherwise unprotect that client.
leak_self_terms() {
  local root="$1" url name owner common main=""
  [ -n "$root" ] || return 0

  url=$(git -C "$root" remote get-url origin 2>/dev/null) || url=""
  url=${url%/}
  url=${url%.git}
  name=${url##*/}
  owner=${url%/*}
  owner=${owner##*[/:]}

  common=$(cd "$root" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd) || common=""
  [ "${common##*/}" = ".git" ] && main=${common%/.git} && main=${main##*/}

  printf '%s\n' "$owner" "$name" "$main" | tr -c '[:alnum:]\n' '\n' | tr '[:upper:]' '[:lower:]' | grep -v '^$' | sort -u
}

# leak_derived_terms [repo-root] — engagement names taken from the project list the
# harness already maintains, one directory per project, so a new client is covered
# the day work starts rather than when somebody remembers to add it. Given a repo
# root, that repo's own identity (leak_self_terms) is left out.
#
# Limit worth knowing: a term matches the form the directory uses. A hyphenated name
# also matches with spaces or underscores, but a concatenated one cannot be split
# back into words, so its spaced prose form needs an entry in the manual list.
leak_derived_terms() {
  local self
  self=$(leak_self_terms "${1:-}")
  if [ -n "$self" ]; then
    comm -23 <(leak_project_terms) <(printf '%s\n' "$self")
  else
    leak_project_terms
  fi
}

leak_project_terms() {
  local dir="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}" name home_prefix stop
  [ -d "$dir" ] || return 0
  # Every project under home starts with the encoded home path, so its segments —
  # the login name among them — identify the machine, not an engagement.
  home_prefix=$(printf '%s' "${HOME:-}" | tr -c '[:alnum:]' '-')
  # The stoplist spans several lines; awk takes it as one line of words.
  stop=$(printf '%s' "$LEAK_STOPWORDS" | tr '\n' ' ')

  for name in "$dir"/*; do
    [ -d "$name" ] || continue
    name=${name##*/}
    # A session in a scratch or system temp folder is no engagement, and its random
    # segments and task words are no names. A clone directly under /tmp keeps its name.
    case "$name" in
      -private-tmp-claude-* | -tmp-claude-* | -private-var-folders-* | -var-folders-*) continue ;;
    esac
    # A Claude worktree folder is its parent project plus `--claude-worktrees-<branch>`.
    # The branch words are generic task vocabulary, not an engagement, so keep the parent only.
    name=${name%%--claude-worktrees-*}
    case "$name" in
      "$home_prefix") name="" ;;
      "$home_prefix"-*) name=${name#"$home_prefix"} ;;
    esac
    printf '%s\n' "${name//-/ }"
  done | tr ' ' '\n' | tr '[:upper:]' '[:lower:]' | awk -v stop="$stop" '
    # One pass over every segment. A process per segment made each scan take
    # five seconds on a machine with a hundred projects.
    BEGIN { n = split(stop, words, " "); for (i = 1; i <= n; i++) skip[words[i]] = 1 }
    length($0) < 3 { next }
    # Pure hex or numeric segments are ids from scratch workspaces, not names.
    /^[0-9a-f]+$/ { next }
    ($0 in skip) { next }
    { print }
  ' | sort -u
}

# leak_scan [--repo <root>] [text] — prints the matched classes, space separated,
# or nothing. With no text argument it scans stdin, so `… | leak_scan` checks the
# piped text instead of an empty string that always comes back clean. --repo names
# the repo the text is published from, so its own name is not a project-name hit.
leak_scan() {
  local text hits="" patterns_file repo=""
  if [ "${1:-}" = "--repo" ]; then
    repo=${2:-}
    shift
    [ $# -gt 0 ] && shift
  fi
  if [ $# -eq 0 ]; then text=$(cat); else text=$1; fi
  patterns_file=$(leak_patterns_file)

  if printf '%s' "$text" | grep -qE '\b[A-Z]{2,10}-[0-9]+\b'; then
    hits=" ticket-key"
  fi

  # A hyphenated name also matches with a space or underscore, so `app-mobile` is
  # caught as "app mobile" in prose.
  while IFS= read -r term; do
    [ -n "$term" ] || continue
    if printf '%s' "$text" | grep -qiwE "${term//-/[-_ ]?}" 2>/dev/null; then
      case "$hits" in
        *project-name*) ;;
        *) hits="$hits project-name" ;;
      esac
      break
    fi
  done <<EOF
$(leak_derived_terms "$repo")
EOF

  if [ -f "$patterns_file" ]; then
    while IFS= read -r pattern; do
      case "$pattern" in '' | '#'*) continue ;; esac
      if printf '%s' "$text" | grep -qiwE "$pattern" 2>/dev/null; then
        case "$hits" in
          *private-pattern*) ;;
          *) hits="$hits private-pattern" ;;
        esac
      fi
    done <"$patterns_file"
  fi

  printf '%s' "$hits"
}

# leak_guard_repo <repo-root> — true when the repo opts in via a committed marker.
leak_guard_repo() {
  [ -n "$1" ] && [ -f "$1/.leak-guard" ]
}

# leak_allow_globs <repo-root> — pathspecs exempt from the staged-content scan,
# read from `allow: <glob>` lines in .leak-guard.
#
# A matcher's own tests have to contain the thing it forbids, so without this the
# gate blocks the commit that adds it and the only way forward is the bypass — which
# is how a guard teaches people to switch it off. The exemption covers file content
# only: a commit MESSAGE is never exempt, since that is where identifiers leak most.
leak_allow_globs() {
  local root="$1" line
  [ -f "$root/.leak-guard" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      'allow:'*)
        line=${line#allow:}
        line=${line# }
        [ -n "$line" ] && printf '%s\n' "$line"
        ;;
    esac
  done <"$root/.leak-guard"
}

# leak_block_explainer — the shared tail of a block message.
leak_block_explainer() {
  local patterns_file
  patterns_file=$(leak_patterns_file)
  echo "  ticket-key      a ticket-shaped identifier: letters, hyphen, digits"
  echo "  project-name    a name taken from the projects you work in, derived automatically"
  echo "  private-pattern an entry in ${patterns_file/#$HOME/~}"
  echo ""
  echo "The matched text is deliberately not shown — echoing it here would be the same disclosure."
  echo "Generalize it: 'a ticket', 'a client project', 'an internal convention'. A lesson that needs"
  echo "the original named is not yet a rule."
}
