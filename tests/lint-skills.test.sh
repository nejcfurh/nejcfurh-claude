#!/usr/bin/env bash
# Regression tests for scripts/lint-skills.sh.
# Run: bash lint-skills.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../scripts/lint-skills.sh"
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1

pass=0
fail=0

# expect <name> <want-exit> <want-substring-or-empty> — runs the linter on ./skills
expect() {
  local name="$1" want_rc="$2" want_out="$3" out rc
  out=$(bash "$SUT" skills 2>&1)
  rc=$?
  if [ "$rc" -eq "$want_rc" ] && { [ -z "$want_out" ] || printf '%s' "$out" | grep -qF -- "$want_out"; }; then
    echo "PASS: $name"
    pass=$((pass + 1))
  else
    echo "FAIL: $name (exit $rc, output: $out)"
    fail=$((fail + 1))
  fi
}

# skill <name> <body> — writes skills/<name>/SKILL.md with valid frontmatter
skill() {
  rm -rf skills && mkdir -p "skills/$1"
  printf -- '---\nname: %s\ndescription: test skill\n---\n\n%s\n' "$1" "$2" >"skills/$1/SKILL.md"
}

skill ok 'Step one: run `git status`.'
expect "clean skill passes" 0 ""

rm -rf skills && mkdir -p skills/nofm && printf 'no frontmatter\n' >skills/nofm/SKILL.md
expect "missing frontmatter fails" 1 "missing 'name:' frontmatter"

skill long "$(seq 1 520)"
expect "body over 500 lines fails" 1 "lines (limit 500)"

skill emil-design-eng "$(seq 1 520)"
expect "vendored long skill is allowed" 0 ""

skill refs 'Work through `./checklist.md`.'
expect "missing sibling reference fails" 1 "references ./checklist.md"

touch skills/refs/checklist.md
expect "existing sibling reference passes" 0 ""

skill pinned 'Run `git diff main...HEAD` for the branch.'
expect "a diff pinned to main fails" 1 "diffs against a hardcoded base branch"

skill pinned2 'Run `git log origin/develop..HEAD`.'
expect "a log pinned to origin/develop fails" 1 "diffs against a hardcoded base branch"

skill based 'Run `git diff origin/<base>...HEAD`; `git diff HEAD` for uncommitted work.'
expect "a named base passes" 0 ""

skill branchy 'Compare `feature/main...HEAD` and `domain..HEAD`.'
expect "a branch merely ending in main passes" 0 ""

skill refs 'Follow `../other/SKILL.md`.'
expect "missing parent-relative reference fails" 1 "references ../other/SKILL.md"

mkdir -p skills/other && printf -- '---\nname: other\ndescription: x\n---\n' >skills/other/SKILL.md
expect "existing parent-relative reference passes" 0 ""

skill outfile 'Write the result to `CONTEXT.md`.'
expect "bare output-file mention is not a reference" 0 ""

skill inj 'Context: !`gh pr view $ARGUMENTS`'
expect "ARGUMENTS inside injection fails" 1 "shell injection"

skill inj0 '- Diff: !`bash "${CLAUDE_SKILL_DIR}/ctx.sh" $0`'
expect "positional arg beside CLAUDE_SKILL_DIR fails" 1 "shell injection"

skill injnamed 'Issue: !`gh issue view $issue`'
expect "named arg inside injection fails" 1 "shell injection"

skill injsafe '- Diff: !`bash "${CLAUDE_SKILL_DIR}/ctx.sh"`
Review PR $ARGUMENTS.'
expect "injection without args plus args in body passes" 0 ""

skill noinj 'Run KEY=!`echo $0` is literal text, not an injection.'
expect "! after a non-space is not an injection" 0 ""

skill adv 'Run:
```bash
git status
```'
out=$(bash "$SUT" skills)
if [ -z "$out" ] && LINT_SKILL_ADVISORY=1 bash "$SUT" skills | grep -q '^WARN: skills/adv/SKILL.md'; then
  echo "PASS: advisory warning only when opted in"
  pass=$((pass + 1))
else
  echo "FAIL: advisory warning only when opted in"
  fail=$((fail + 1))
fi

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
