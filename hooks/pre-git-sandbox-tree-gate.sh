#!/usr/bin/env bash
# PreToolUse (Bash, git *): block git commands that rewrite many working-tree
# files while the command sandbox is on.
#
# Sibling of pre-git-sandbox-config-gate.sh. That one covers .git/config writes;
# this one covers the working tree, which fails the same way for a different
# reason: the sandbox's write allowlist denies paths the checkout needs, and git
# reports "unable to unlink old '<path>': Operation not permitted" per file and
# then aborts — after having already written an unknown number of the others.
#
# Measured consequence of a sandboxed pull into a repo with denied paths (agent
# config directories, a lockfile): several hundred files were rewritten in the
# working tree, HEAD never moved, and `git status` showed a wall of modified
# files that looked like uncommitted work. Distinguishing "half-applied upstream
# content" from "someone's real edits" is the expensive part — the tree has to be
# diffed against the remote to tell them apart before anything can be discarded.
#
# So this stops the command and names the fix, rather than letting it half-run.
#
# Blocks: pull, merge, rebase, stash pop/apply, and checkout/switch of a branch
# or commit (a tree swap). Leaves alone: fetch (writes only .git refs/objects,
# which the sandbox allows), and checkout of specific paths.
#
# The sandbox flag is read from tool_input.dangerouslyDisableSandbox, which the
# payload carries as `true` when set and omits when not — so the unsandboxed
# retry this gate asks for passes straight through.
#
# Bypass: set SKIP_GIT_SANDBOX_TREE_GATE to any non-empty value.

set -u

[ -n "${SKIP_GIT_SANDBOX_TREE_GATE:-}" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

sandbox_off=$(printf '%s' "$payload" | jq -r '.tool_input.dangerouslyDisableSandbox // empty' 2>/dev/null)
[ "$sandbox_off" = "true" ] && exit 0

# Strip here-document bodies and quoted strings so a commit message, branch name
# or file written through a heredoc mentioning "pull" cannot trigger the gate.
# shellcheck source=hooks/gh-cmd-lib.sh
. "$(dirname "$0")/gh-cmd-lib.sh"
scrubbed=$(gh_cmd_unquote "$cmd" blank)

# Global options may sit between `git` and the subcommand (`git -C <path> pull`,
# `git -c k=v merge`), so match the subcommand past them rather than the literal
# "git pull" substring.
GLOBAL_OPTS='( +(-C +[^ ]+|-c +[^ ]+|--git-dir=[^ ]*|--work-tree=[^ ]*|--exec-path=[^ ]*|--namespace=[^ ]*|--no-pager|--paginate|-p))*'

sub_used() { # sub_used <subcommand-alternation>
  printf '%s' "$scrubbed" | grep -Eq "(^|[^[:alnum:]_-])git${GLOBAL_OPTS} +($1)([^[:alnum:]_-]|\$)"
}

matched=""
if   sub_used 'pull';   then matched="git pull"
elif sub_used 'merge';  then matched="git merge"
elif sub_used 'rebase'; then matched="git rebase"
fi

if [ -z "$matched" ] && sub_used 'stash'; then
  case "$scrubbed" in
    *" pop"*|*" apply"*) matched="git stash pop/apply" ;;
  esac
fi

# checkout/switch that moves HEAD swaps the whole tree. `checkout -- <path>` and
# `checkout <ref> -- <path>` touch only the named paths, so leave those alone. Read
# per command: a ` -- ` in another command on the line exempts nothing.
if [ -z "$matched" ]; then
  scrubbed=$(printf '%s\n' "$scrubbed" | tr ';&|' '\n\n\n' | grep -v ' -- ')
  if sub_used 'checkout|switch'; then matched="git checkout/switch"; fi
fi

[ -n "$matched" ] || exit 0

"$(dirname "$0")/record-gate-block.sh" "pre-git-sandbox-tree-gate" "$payload" 2>/dev/null || true
cat >&2 <<EOF
Blocked: \`$matched\` under the command sandbox.

The sandbox denies writes to some paths a tree-rewriting git command needs, and
git aborts AFTER partially rewriting the working tree — HEAD does not move, so
the result looks like a pile of uncommitted changes that are actually
half-applied upstream content. Telling those apart from real edits costs far
more than the retry.

Fix: re-run this exact command with dangerouslyDisableSandbox: true.

If the tree is already in that state: diff it against the remote ref before
discarding anything — the files that match upstream are the half-applied ones.
Bypass this gate with SKIP_GIT_SANDBOX_TREE_GATE=1.
EOF
exit 2
