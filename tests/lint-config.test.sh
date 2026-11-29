#!/usr/bin/env bash
# Regression tests for scripts/lint-config.sh: every failure message it can print
# has a case here. The unbroken copy must pass.
#
# One lint run costs about 4 s, almost all of it process spawns, so a run per case
# made this the slowest suite. Each broken copy instead carries several breaks
# that no check reads together, and each break is asserted by its own message,
# which names the file it is about. Breaks that stop other checks from reading
# their input (invalid JSON, no README skills row) get a copy of their own.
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

out=""
rc=0
lint() { # lint <repo> — one run; the cases after it read $out and $rc
  out=$(bash "$1/scripts/lint-config.sh" 2>&1)
  rc=$?
}

has() { # has <name> <text> — the last run failed and printed <text> on a FAIL line
  if [ "$rc" -eq 1 ] && printf '%s\n' "$out" | grep -F 'FAIL: ' | grep -qF -- "$2"; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 (rc=$rc, want 1 and: $2)"
    fail=$((fail + 1))
  fi
}

lacks() { # lacks <name> <text> — the last run printed no FAIL line with <text>
  if printf '%s\n' "$out" | grep -F 'FAIL: ' | grep -qF -- "$2"; then
    echo "FAIL: $1"
    fail=$((fail + 1))
  else
    echo "PASS: $1"
    pass=$((pass + 1))
  fi
}

mutate() { # mutate <json file> <jq filter>
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/lint-config-json.XXXXXX") || exit 1
  jq "$2" "$1" >"$tmp" && mv "$tmp" "$1"
}

edit() { # edit <file> <sed expression> — in place on BSD and GNU sed alike
  sed -e "$2" "$1" >"$1.tmp" && cat "$1.tmp" >"$1" && rm -f "$1.tmp"
}

# --- the repo as committed ----------------------------------------------------
r=$(copy_repo)
lint "$r"
if [ "$rc" -eq 0 ]; then
  echo "PASS: the repo as committed passes"
  pass=$((pass + 1))
else
  echo "FAIL: the repo as committed passes (rc=$rc)"
  printf '%s\n' "$out" | grep -E 'FAIL' | sed 's/^/    /'
  fail=$((fail + 1))
fi

# --- copy 1: settings.json wiring ---------------------------------------------
r=$(copy_repo)
s="$r/settings.json"
mutate "$s" 'walk(if type == "string" and test("pre-message-pronoun-gate") then sub("exec \"\\$HOOK\""; "\"$HOOK\" || true") else . end)'
mutate "$s" 'walk(if type == "string" and test("gh-gate-dispatch") then sub("exec \"\\$HOOK\""; "\"$HOOK\" || true") else . end)'
mutate "$s" '.permissions.deny = []'
mutate "$s" 'del(.hooks.UserPromptExpansion) | .hooks.PostToolUse |= map(select(.matcher != "Skill"))'
mutate "$s" '.hooks.PreToolUse |= map(if .matcher == "Write|Edit" then .hooks |= map(select(.command | test("coauthor") | not)) else . end)'
mutate "$s" '.hooks.Stop[0].hooks += [{type: "command", command: "\"$HOME/.claude/hooks/pre-ghost-gate.sh\""}]'
mutate "$s" 'del(.extraKnownMarketplaces["nejcfurh-claude"]) | .enabledPlugins["config-status@nejcfurh-claude"] = false'
lint "$r"
has "a blocking hook wired with || true fails" \
  "pre-message-pronoun-gate.sh blocks with exit 2 but settings.json does not exec it"
has "a dispatcher that blocks with a one-line exit 2 fails when wired with || true" \
  "gh-gate-dispatch.sh blocks with exit 2 but settings.json does not exec it"
has "settings.json without deny rules fails" "settings.json has no permissions.deny rules"
has "an unwired hook fails" "hooks/record-skill-use.sh is neither wired in settings.json nor called"
has "a hook missing from a matcher its header declares fails" \
  "pre-commit-coauthor-gate.sh declares PreToolUse (Write|Edit) but nothing under that matcher"
lacks "coauthor gate counts as reachable through git-gate-dispatch.sh" \
  "pre-commit-coauthor-gate.sh is neither wired"
has "settings.json naming a hook that does not exist fails" \
  "settings.json references hooks/pre-ghost-gate.sh, which does not exist in the repo"
has "an undeclared plugin marketplace fails" \
  "settings.json extraKnownMarketplaces does not declare 'nejcfurh-claude'"
has "a plugin that is not enabled fails" \
  "settings.json enabledPlugins does not enable config-status@nejcfurh-claude"

# --- copy 2: files beside settings.json, and settings.json without PreToolUse --
# Dropping PreToolUse unwires many hooks; no case below reads that wiring.
r=$(copy_repo)
: >"$r/hooks/pre-new-unlisted-gate.sh"
chmod +x "$r/hooks/pre-new-unlisted-gate.sh"
mkdir -p "$r/skills/new-unlisted-skill" "$r/skills/no-description"
printf -- '---\nname: new-unlisted-skill\ndescription: A fixture.\n---\n' >"$r/skills/new-unlisted-skill/SKILL.md"
printf -- '---\nname: no-description\n---\n' >"$r/skills/no-description/SKILL.md"
rm -rf "$r/skills/log-papercut"
edit "$r/hooks/pre-merge-gate.sh" 's/"pre-merge-gate" "\$payload"/"merge" "$payload"/'
printf 'if then\n' >"$r/scripts/broken-syntax.sh"
chmod +x "$r/scripts/broken-syntax.sh"
chmod -x "$r/scripts/chime.sh"
edit "$r/scripts/setup.sh" '/^  "agents"$/d'
edit "$r/hooks/symlink-check.sh" 's/^ITEMS="CLAUDE.md settings.json rules /ITEMS="CLAUDE.md settings.json ghost-dir /'
mutate "$r/plugins/config-status/.claude-plugin/plugin.json" '.name = "another-plugin"'
mutate "$r/.claude-plugin/marketplace.json" '.plugins[0].source = "./plugins/ghost"'
printf -- '---\ndescription: A fixture.\n---\n' >"$r/agents/nameless.md"
printf -- '---\nname: undescribed\n---\n' >"$r/agents/undescribed.md"
printf '\nRun /no-such-command first.\n' >>"$r/rules/communication.md"
mutate "$r/settings.json" 'del(.hooks.PreToolUse)'
lint "$r"
has "settings.json without PreToolUse hooks fails" "settings.json has no PreToolUse hooks"
has "a hook the README does not name fails" "README.md does not name hooks/pre-new-unlisted-gate.sh"
has "a skill the README does not name fails" "README.md skills row does not name skills/new-unlisted-skill"
has "a README skill name with no skill folder fails" \
  "README.md skills row names \`log-papercut\`, which is not a skill in this repo"
has "a gate that records blocks under another name fails" \
  "hooks/pre-merge-gate.sh records its blocks as 'merge', not 'pre-merge-gate'"
has "a script that fails bash -n fails" "scripts/broken-syntax.sh fails bash -n"
has "a script that is not executable fails" "scripts/chime.sh is not executable"
has "a wired script that is not executable fails" \
  "scripts/chime.sh is referenced by settings.json but not executable"
has "a directory setup.sh does not link fails" \
  "agents exists in the repo but is missing from ITEMS in scripts/setup.sh"
has "a directory symlink-check.sh does not watch fails" \
  "rules exists in the repo but is missing from ITEMS in hooks/symlink-check.sh"
has "symlink-check.sh watching a missing item fails" \
  "hooks/symlink-check.sh watches 'ghost-dir', which no longer exists in the repo"
has "a plugin manifest naming another plugin fails" \
  "plugins/config-status/.claude-plugin/plugin.json is missing, invalid, or names another plugin"
has "a plugin the marketplace does not list fails" \
  "plugins/config-status is not listed in .claude-plugin/marketplace.json with source ./plugins/config-status"
has "a marketplace source with no folder fails" \
  "marketplace.json lists ./plugins/ghost, which does not exist in the repo"
has "a skill lint failure is reported" "skills/no-description/SKILL.md missing 'description:' frontmatter"
has "an agent without a name fails" "agents/nameless.md missing 'name:' frontmatter"
has "an agent without a description fails" "agents/undescribed.md missing 'description:' frontmatter"
has "a slash command that resolves to nothing fails" "reference to /no-such-command"

# --- copy 3: inputs other checks cannot read once broken ----------------------
r=$(copy_repo)
printf '{ not json\n' >"$r/settings.json"
printf '{ not json\n' >"$r/.claude-plugin/marketplace.json"
edit "$r/README.md" '/^| `skills\/` |/d'
lint "$r"
has "settings.json that is not JSON fails" "settings.json is not valid JSON"
has "a marketplace file that is not JSON fails" ".claude-plugin/marketplace.json is missing or not valid JSON"
has "a README without a skills row fails" "README.md has no skills/ row in the What's inside table"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
