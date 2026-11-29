#!/usr/bin/env bash
# Structural checks for skills: frontmatter, body size, sibling-file
# references, and argument placeholders inside load-time shell injection.
# Usage: lint-skills.sh <skills-dir>
# Prints one FAIL line per problem; exits 1 when any check fails.
# LINT_SKILL_ADVISORY=1 also prints WARN lines for skills that run commands
# but have no failure/recovery section (never fails the run).
set -u

dir="${1:?usage: lint-skills.sh <skills-dir>}"
max_lines="${LINT_SKILL_MAX_LINES:-500}"
# Vendored verbatim from emilkowalski/skills (NOTICE.md): trimming happens
# upstream or after its ablation eval, not by editing the copy here.
long_ok=" emil-design-eng "
errors=0

fail() {
  echo "FAIL: $1"
  errors=$((errors + 1))
}

for f in "$dir"/*/SKILL.md; do
  [ -f "$f" ] || continue
  skill_dir=$(dirname "$f")
  name=$(basename "$skill_dir")
  rel="skills/$name/SKILL.md"

  head -20 "$f" | grep -q '^name:' || fail "$rel missing 'name:' frontmatter"
  head -20 "$f" | grep -q '^description:' || fail "$rel missing 'description:' frontmatter"

  lines=$(wc -l <"$f" | tr -d '[:space:]')
  if [ "$lines" -gt "$max_lines" ]; then
    case "$long_ok" in
      *" $name "*) : ;;
      *) fail "$rel has $lines lines (limit $max_lines): move detail into reference files loaded on demand" ;;
    esac
  fi

  # Only ./ and ../ paths are file references, resolved from the skill folder;
  # bare `X.md` mentions are usually files the skill tells the agent to write
  # (CONTEXT.md, STATE.md).
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    [ -e "$skill_dir/$ref" ] || fail "$rel references $ref, which does not exist relative to skills/$name/"
  done <<EOF
$(grep -oE '(\.\./|\./)[A-Za-z0-9_./-]+\.md' "$f" | sort -u)
EOF

  # Claude Code pastes arguments into the command text before the shell
  # parses it, so an argument containing a quote runs as its own command.
  # ${CLAUDE_SKILL_DIR} and friends are upper-case and stay allowed.
  if grep -qE '(^|[[:space:]])!`[^`]*\$(ARGUMENTS|[0-9]|\{?[a-z_])' "$f"; then
    fail "$rel puts an argument placeholder inside a !\`command\` injection (shell injection): pass arguments in the prompt body and let the agent run the command"
  fi

  # A range pinned to one branch name diffs the wrong commits in a repo whose
  # base is another branch, and on every stacked branch.
  if grep -qE '(^|[^A-Za-z0-9_./-])(origin/)?(main|master|develop)\.\.\.?(HEAD|@)' "$f"; then
    fail "$rel diffs against a hardcoded base branch: name the base, from the PR or scripts/detect-parent-branch.sh"
  fi

  if [ "${LINT_SKILL_ADVISORY:-0}" = 1 ] \
    && grep -qE '```(bash|sh)|`(git|gh) ' "$f" \
    && ! grep -qiE '^#+ .*(recover|fail|error|troubleshoot)' "$f"; then
    echo "WARN: $rel runs commands but has no failure/recovery section"
  fi
done

[ "$errors" -eq 0 ]
