#!/usr/bin/env bash
# Regression tests for the hook-wiring checks in scripts/lint-config.sh. Each
# case copies the repo into a throwaway dir, breaks settings.json one way, and
# expects lint to name that break. The unbroken copy must pass.
# Run: bash lint-config.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

pass=0
fail=0

COPIES=$(mktemp -d "${TMPDIR:-/tmp}/lint-config.XXXXXX") || exit 1
trap 'rm -rf "$COPIES"' EXIT

copy_repo() { # -> prints a fresh copy of the repo, without .git or worktrees
  local d
  d=$(mktemp -d "$COPIES/repo.XXXXXX") || exit 1
  (cd "$REPO" && tar -cf - --exclude ./.git --exclude ./.claude/worktrees .) | (cd "$d" && tar -xf -)
  printf '%s\n' "$d"
}

last_out=""
expect() { # expect <name> <want-rc> <want-text|""> <repo>
  local name="$1" want_rc="$2" want_text="$3" repo="$4" out rc
  out=$(bash "$repo/scripts/lint-config.sh" 2>&1)
  rc=$?
  last_out=$out
  if [ "$rc" -eq "$want_rc" ] && { [ -z "$want_text" ] || printf '%s' "$out" | grep -qF "$want_text"; }; then
    echo "PASS: $name"
    pass=$((pass + 1))
  else
    echo "FAIL: $name (rc=$rc, want $want_rc${want_text:+, text: $want_text})"
    printf '%s\n' "$out" | grep -E 'FAIL' | sed 's/^/    /'
    fail=$((fail + 1))
  fi
}

mutate() { # mutate <repo> <jq filter>
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/lint-config-json.XXXXXX") || exit 1
  jq "$2" "$1/settings.json" >"$tmp" && mv "$tmp" "$1/settings.json"
}

r=$(copy_repo)
expect "the repo as committed passes" 0 "" "$r"

r=$(copy_repo)
mutate "$r" 'walk(if type == "string" and test("pre-message-pronoun-gate") then sub("exec \"\\$HOOK\""; "\"$HOOK\" || true") else . end)'
expect "a blocking hook wired with || true fails" 1 \
  "pre-message-pronoun-gate.sh blocks with exit 2 but settings.json does not exec it" "$r"

r=$(copy_repo)
: > "$r/hooks/pre-new-unlisted-gate.sh"
chmod +x "$r/hooks/pre-new-unlisted-gate.sh"
expect "a hook the README does not name fails" 1 \
  "README.md does not name hooks/pre-new-unlisted-gate.sh" "$r"

r=$(copy_repo)
mkdir -p "$r/skills/new-unlisted-skill"
printf -- '---\nname: new-unlisted-skill\ndescription: A fixture.\n---\n' > "$r/skills/new-unlisted-skill/SKILL.md"
expect "a skill the README does not name fails" 1 \
  "README.md skills row does not name skills/new-unlisted-skill" "$r"

r=$(copy_repo)
rm -rf "$r/skills/log-papercut"
expect "a README skill name with no skill folder fails" 1 \
  "README.md skills row names \`log-papercut\`, which is not a skill in this repo" "$r"

r=$(copy_repo)
mutate "$r" '.permissions.deny = []'
expect "settings.json without deny rules fails" 1 "settings.json has no permissions.deny rules" "$r"

r=$(copy_repo)
mutate "$r" 'walk(if type == "string" and test("gh-gate-dispatch") then sub("exec \"\\$HOOK\""; "\"$HOOK\" || true") else . end)'
expect "a dispatcher that blocks with a one-line exit 2 fails when wired with || true" 1 \
  "gh-gate-dispatch.sh blocks with exit 2 but settings.json does not exec it" "$r"

r=$(copy_repo)
sed 's/"pre-merge-gate" "\$payload"/"merge" "$payload"/' "$r/hooks/pre-merge-gate.sh" >"$r/hooks/pre-merge-gate.tmp" \
  && cat "$r/hooks/pre-merge-gate.tmp" >"$r/hooks/pre-merge-gate.sh" && rm -f "$r/hooks/pre-merge-gate.tmp"
expect "a gate that records blocks under another name fails" 1 \
  "hooks/pre-merge-gate.sh records its blocks as 'merge', not 'pre-merge-gate'" "$r"

r=$(copy_repo)
mutate "$r" 'del(.hooks.UserPromptExpansion) | .hooks.PostToolUse |= map(select(.matcher != "Skill"))'
expect "an unwired hook fails" 1 \
  "hooks/record-skill-use.sh is neither wired in settings.json nor called" "$r"

r=$(copy_repo)
mutate "$r" '.hooks.PreToolUse |= map(if .matcher == "Write|Edit" then .hooks |= map(select(.command | test("coauthor") | not)) else . end)'
expect "a hook missing from a matcher its header declares fails" 1 \
  "pre-commit-coauthor-gate.sh declares PreToolUse (Write|Edit) but nothing under that matcher" "$r"

if printf '%s' "$last_out" | grep -qF "pre-commit-coauthor-gate.sh is neither wired"; then
  echo "FAIL: coauthor gate reported unreachable although git-gate-dispatch.sh calls it"
  fail=$((fail + 1))
else
  echo "PASS: coauthor gate counts as reachable through git-gate-dispatch.sh"
  pass=$((pass + 1))
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
