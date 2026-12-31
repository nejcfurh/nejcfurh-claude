#!/usr/bin/env bash
# PreToolUse (Bash, gh): block PR merges — the user merges PRs manually.
# Catches `gh pr merge` anywhere in the command (compound forms included) and
# the API fallbacks: `gh api … pulls/<n>/merge`, its path quoted or not, and a
# `gh api graphql` merge or auto-merge mutation. Permission-rule globs only
# catch the literal prefix `gh pr merge …`.
# Bypass: set SKIP_MERGE_GATE to any non-empty value.

set -u

[ -n "${SKIP_MERGE_GATE:-}" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0

# Strip heredoc bodies and quoted spans before matching — 'gh pr merge'
# inside a PR body or commit message is prose, not a merge. Heredocs go
# first (they are line-based); then newlines are collapsed so multi-line
# quoted arguments strip as one span.
# shellcheck source=hooks/gh-cmd-lib.sh
. "$(dirname "$0")/gh-cmd-lib.sh"
stripped=$(gh_cmd_scrub_heredocs "$cmd" | tr '\n' ' ' | sed -e "s/'[^']*'//g" -e 's/"[^"]*"//g')

# api_merge_call: true when a `gh api` call has a merge path as its endpoint, or
# is a graphql call whose query merges or arms auto-merge. The strip above deletes
# a quoted argument, so this reads shell words with their quotes resolved instead.
# Only the endpoint and the query count: a `-f body=…` that mentions a merge is
# prose. A query held elsewhere in the command (a variable, a heredoc, stdin) is
# looked up in the whole command; a query file is not opened.
mutation='(mergePullRequest|enablePullRequestAutoMerge)[ \t]*[(]'
api_merge_call() {
  elsewhere=0
  case "$cmd" in
    *pulls*merge* | *mergePullRequest* | *enablePullRequestAutoMerge*) ;;
    *) return 1 ;;
  esac
  # shellcheck source=hooks/git-cmd-lib.sh
  . "$(dirname "$0")/git-cmd-lib.sh"
  printf '%s' "$cmd" | tr '\n\t' '  ' | grep -Eq "$mutation" && elsewhere=1

  # The tokenizer splits a word at an unquoted brace or parenthesis, so `{owner}`,
  # `${N}` and `pulls/$(…)/merge` are flattened first.
  gh_cmd_scrub_heredocs "$cmd" \
    | sed -E -e 's/[{]([A-Za-z_][A-Za-z0-9_]*)[}]/\1/g' -e 's#pulls/[$][(][^)]*[)]/merge#pulls/N/merge#g' \
    | _git_cmd_tokenize \
    | awk -v mutation="$mutation" -v elsewhere="$elsewhere" '
      function reset() { api[d] = 0; prev[d] = ""; skip[d] = 0; endpoint[d] = ""; merges[d] = 0 }
      BEGIN { d = 0; reset() }
      /^S/ { reset(); next }
      /^O/ { d++; reset(); next }
      /^R/ { if (d > 0) d--; next }
      {
        t = substr($0, 2)
        if (!api[d]) {
          if (t == "api" && prev[d] ~ /(^|\/)gh$/) api[d] = 1
          prev[d] = t
          next
        }
        if (t ~ /^(--(raw-)?field=|-[fF])?query=/) {
          if (elsewhere && t ~ /query=(@|[$][(]|[$][A-Za-z_][A-Za-z0-9_]*$)/) merges[d] = 1
          # A string inside the query is data: a comment body may name the mutation.
          gsub(/"([^"\\]|\\.)*"/, "", t)
          if (t ~ mutation) merges[d] = 1
        }
        if (elsewhere && t ~ /^--input(=|$)/) merges[d] = 1
        if (skip[d]) skip[d] = 0
        else if (t ~ /^(-i?[XHfFqtp]|--(method|header|raw-field|field|jq|template|input|cache|preview|hostname))$/) skip[d] = 1
        else if (t !~ /^-/ && endpoint[d] == "") endpoint[d] = t
        if (endpoint[d] ~ /(^|\/)pulls\/[^\/]+\/merge\/?([?#].*)?$/ || (endpoint[d] == "graphql" && merges[d])) { hit = 1; exit }
      }
      END { exit !hit }'
}

if ! printf '%s\n' "$stripped" | grep -Eq "gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|\$)"; then
  printf '%s\n' "$stripped" | grep -Eq "gh[[:space:]]+api[[:space:]][^;|&]*pulls/[^[:space:]/]+/merge" \
    || api_merge_call || exit 0
fi

"$(dirname "$0")/record-gate-block.sh" "pre-merge-gate" "$payload" 2>/dev/null || true
{
  echo "Blocked: merging PRs is reserved for the user — never merge on their behalf."
  echo "Hand them the exact command to run instead, in their own Terminal tab."
  echo "Bypass (human-only): the user runs the command in their own Terminal tab, or exports SKIP_MERGE_GATE=1 in their shell."
} >&2
exit 2
