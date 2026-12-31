#!/usr/bin/env bash
# PostToolUse (Bash, git *): when a pull, rebase, merge or branch switch changed a
# lockfile, tell the model to reinstall. The packages on disk are then older than
# the code, and the type errors or test failures they cause read as a defect of the
# branch. It never runs the install.
#
# What moved is read from the reflog, not guessed from the command: only entries
# written while the command ran count, so a failed pull, an "up to date" merge and
# `git checkout -- <file>` stay silent. A rebase counts from its (start) entry, so
# `git rebase --continue` reports what the whole rebase brought in.
#
# Known limits: a command that exits non-zero fires another event, and one sent to
# the background has not moved anything yet when this runs.
#
# Non-blocking and advisory, so no bypass: unwire it in settings.json to stop it.

set -u

# Read first: the window below ends where the command ended, not after the parsing.
now=$(date +%s)
payload=$(cat 2>/dev/null) || exit 0
command -v jq >/dev/null 2>&1 || exit 0

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
# Runs on every git command: leave before the parsing when no word can match.
case "$cmd" in
  *pull* | *rebase* | *merge* | *switch* | *checkout*) ;;
  *) exit 0 ;;
esac

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=hooks/hook-output-lib.sh
. "$HOOK_DIR/hook-output-lib.sh"
# shellcheck source=hooks/git-cmd-lib.sh
. "$HOOK_DIR/git-cmd-lib.sh"
# shellcheck source=hooks/gh-cmd-lib.sh
. "$HOOK_DIR/gh-cmd-lib.sh"

# The hook process starts in the session's original project dir, not the checkout
# the Bash tool is in after a persisted `cd`.
payload_cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null)
if [ -n "$payload_cwd" ] && [ -d "$payload_cwd" ]; then
  cd "$payload_cwd" 2>/dev/null || exit 0
fi

tops=""
for sub in pull rebase merge switch checkout; do
  case "$cmd" in *"$sub"*) ;; *) continue ;; esac
  git_cmd_scan "$sub" "$cmd"
  i=0
  while [ "$i" -lt "${GIT_CMD_N:-0}" ]; do
    repo=$(git_cmd_repo "${GIT_CMD_CPATH[$i]}") \
      && tops="$tops$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)
"
    i=$((i + 1))
  done
done
tops=$(printf '%s' "$tops" | sort -u)
[ -n "$tops" ] || exit 0

# The same command already installed.
if gh_cmd_unquote "$cmd" blank \
  | grep -qE '(^|[;&|({[:space:]])((pnpm|npm|yarn|bun)[[:space:]]([^;&|]*[[:space:]])?(install|i|ci)([[:space:];&|)}>]|$)|yarn[[:space:]]*([;&|)}>]|$|-))'; then
  exit 0
fi

ms=$(printf '%s' "$payload" | jq -r '.duration_ms // 5000 | floor' 2>/dev/null) || ms=5000
case "$ms" in '' | *[!0-9]*) ms=5000 ;; esac
# Reflog times are whole seconds, and a loaded machine starts the hook late.
since=$((now - ms / 1000 - 2))

# moved_range <top>: "<old> <new>" for the checkout's moves since $since, or nothing.
moved_range() {
  git -C "$1" reflog -n 500 --date=unix --format='%H%x09%gd%x09%gs' 2>/dev/null | awk -F'\t' -v since="$since" '
    open { old = $1; open = 0 }
    {
      ts = $2; sub(/^.*\{/, "", ts); sub(/\}.*$/, "", ts)
      if (!chain) {
        if (ts + 0 < since) exit
        if (new == "" && $3 ~ /^commit/) next
        if ($3 !~ /^(checkout|merge|pull|rebase)/) exit
      }
      if (new == "") new = $1
      open = 1
      if ($3 ~ /\(start\)/) chain = 0
      else if ($3 ~ /^(rebase|pull)[^:]*\([a-z]+\)/) chain = 1
    }
    END { if (new != "" && !open && old != new) print old, new }
  '
}

lines=""
while IFS= read -r top; do
  range=$(moved_range "$top")
  [ -n "$range" ] || continue
  while IFS= read -r file; do
    [ -n "$file" ] && [ -f "$top/$file" ] || continue
    dir=$(dirname "$top/$file")
    # Nothing installed means nothing stale, and a missing package says so itself.
    [ -d "$dir/node_modules" ] || continue
    case "$file" in
      *pnpm-lock.yaml) pm=pnpm ;;
      *package-lock.json) pm=npm ;;
      *yarn.lock) pm=yarn ;;
      *) pm=bun ;;
    esac
    lines="$lines
- ${dir%/.}: \`$pm install\` ($(basename "$file") changed)"
  done <<EOT
$(git -C "$top" diff --name-only --no-relative "${range% *}" "${range#* }" -- \
    ':(top,glob)**/pnpm-lock.yaml' ':(top,glob)**/package-lock.json' \
    ':(top,glob)**/yarn.lock' ':(top,glob)**/bun.lock' ':(top,glob)**/bun.lockb' 2>/dev/null)
EOT
done <<EOT
$tops
EOT
[ -n "$lines" ] || exit 0

hook_warn PostToolUse <<EOT
[lockfile] This git command changed a lockfile, so the installed packages can be older than the code. Reinstall before the next build, typecheck or test; an error before that can come from the old packages and not from the branch.$lines
EOT
exit 0
