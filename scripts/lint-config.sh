#!/usr/bin/env bash
# Lint this config repo itself: hook wiring, script health, skill/agent
# frontmatter, and dead slash-command references in the rule files.
# Run from anywhere: bash scripts/lint-config.sh
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
errors=0

err() {
  echo "FAIL: $1"
  errors=$((errors + 1))
}

ok() {
  echo "  ok: $1"
}

echo "== settings.json"
if ! jq -e . "$REPO/settings.json" >/dev/null 2>&1; then
  err "settings.json is not valid JSON"
else
  ok "valid JSON"
fi
# Valid JSON with the gates gone is the failure a bad merge leaves behind.
jq -e '.hooks.PreToolUse[0].hooks | length > 0' "$REPO/settings.json" >/dev/null 2>&1 \
  || err "settings.json has no PreToolUse hooks"
jq -e '.permissions.deny | length > 0' "$REPO/settings.json" >/dev/null 2>&1 \
  || err "settings.json has no permissions.deny rules"

echo "== hook wiring"
# Every hooks/<name>.sh referenced in settings.json must exist and be executable.
refs=$(jq -r '.. | .command? // empty' "$REPO/settings.json" \
  | grep -oE '\$HOME/\.claude/(hooks|scripts)/[A-Za-z0-9._-]+\.sh' \
  | sed 's|\$HOME/\.claude/||' | sort -u)
while IFS= read -r ref; do
  [ -n "$ref" ] || continue
  if [ ! -f "$REPO/$ref" ]; then
    err "settings.json references $ref, which does not exist in the repo"
  elif [ ! -x "$REPO/$ref" ]; then
    err "$ref is referenced by settings.json but not executable"
  else
    ok "$ref"
  fi
done <<EOF
$refs
EOF

# The reverse direction: a hook nobody wires passes its own suite and enforces
# nothing. Each hooks/*.sh must be wired in settings.json or called or sourced
# by another hook or script (dispatched gates, shared libraries).
for f in "$REPO"/hooks/*.sh; do
  name=$(basename "$f")
  printf '%s\n' "$refs" | grep -qxF "hooks/$name" && continue
  grep -lF "$name" "$REPO"/hooks/*.sh "$REPO"/scripts/*.sh 2>/dev/null | grep -vqxF "$f" && continue
  err "hooks/$name is neither wired in settings.json nor called by another hook or script"
done
ok "every hook is reachable"

# A hook that blocks with exit 2 must be wired with exec: `"$HOOK" || true`
# turns its exit 2 into 0, so the block never happens.
while IFS= read -r cmd; do
  name=$(printf '%s' "$cmd" | grep -oE 'hooks/[A-Za-z0-9._-]+\.sh' | head -1)
  [ -n "$name" ] && [ -f "$REPO/$name" ] || continue
  # `exit 2` anywhere on a code line counts: a dispatcher blocks with
  # `[ "$rc" -eq 2 ] && exit 2`, which a line-start match does not see.
  grep -vE '^[[:space:]]*#' "$REPO/$name" | grep -qE '(^|[[:space:];&|])exit 2([[:space:];]|$)' || continue
  case "$cmd" in
    *'exec "$HOOK"'*) ;;
    *) err "$name blocks with exit 2 but settings.json does not exec it, so the block is discarded" ;;
  esac
done <<EOF
$(jq -r '.. | .command? // empty' "$REPO/settings.json")
EOF
ok "blocking hooks are wired with exec"

# A gate records its blocks under its own file name. `/retro gates` lists gates
# by file name, so a block recorded under any other name counts for no gate.
for f in "$REPO"/hooks/*.sh; do
  name=$(basename "$f" .sh)
  [ "$name" = "record-gate-block" ] && continue
  while IFS= read -r recorded; do
    [ -n "$recorded" ] || continue
    [ "$recorded" = "$name" ] || err "hooks/$name.sh records its blocks as '$recorded', not '$name'"
  done <<EOF
$(grep -oE '(record-gate-block\.sh"|"\$HELPER") "?[A-Za-z0-9_-]+"? "\$payload"' "$f" \
    | sed -E 's/^[^ ]+ "?([A-Za-z0-9_-]+)"? .*/\1/')
EOF
done
ok "gates record blocks under their file name"

# A hook whose header declares a tool matcher, e.g. "# PreToolUse (Write|Edit):",
# must be wired under that matcher, directly or through a dispatcher wired there
# that calls it. One script can serve several matchers; each one is checked.
while IFS='|' read -r name event matcher; do
  [ -n "$name" ] || continue
  cmds=$(jq -r --arg e "$event" --arg m "$matcher" \
    '.hooks[$e][]? | select(.matcher == $m) | .hooks[].command' "$REPO/settings.json")
  found=0
  for wired in $(printf '%s\n' "$cmds" | grep -oE 'hooks/[A-Za-z0-9._-]+\.sh' | sort -u); do
    if [ "$wired" = "hooks/$name" ] || grep -qF "$name" "$REPO/$wired" 2>/dev/null; then
      found=1
      break
    fi
  done
  [ "$found" -eq 1 ] || err "hooks/$name declares $event ($matcher) but nothing under that matcher in settings.json runs it"
done <<EOF
$(for f in "$REPO"/hooks/*.sh; do
  sed -nE 's/^# (PreToolUse|PostToolUse) \(([A-Za-z]+(\|[A-Za-z]+)*)[,)].*/\1|\2/p' "$f" \
    | sed "s/^/$(basename "$f")|/"
done)
EOF
ok "declared matchers are wired"

echo "== shell script syntax + executable bits"
for f in "$REPO"/hooks/*.sh "$REPO"/scripts/*.sh "$REPO"/tests/*.sh; do
  rel="${f#"$REPO"/}"
  if ! bash -n "$f" 2>/dev/null; then
    err "$rel fails bash -n"
  fi
  case "$rel" in
    hooks/*|scripts/*)
      [ -x "$f" ] || err "$rel is not executable"
      ;;
  esac
done
ok "bash -n + executable bits checked"

echo "== setup.sh / symlink-check.sh item coverage"
# Every top-level config entry Claude Code consumes must be symlinked by
# setup.sh and watched by symlink-check.sh — a new directory that is not
# listed silently never reaches ~/.claude. setup.sh may list EXTRA items
# (tombstones that clean up dangling links); symlink-check.sh must not.
setup_items=$(sed -n '/^ITEMS=(/,/^)/p' "$REPO/scripts/setup.sh" | grep -oE '"[^"]+"' | tr -d '"' | tr '\n' ' ')
check_items=$(grep -m1 '^ITEMS=' "$REPO/hooks/symlink-check.sh" | sed 's/^ITEMS="//; s/"$//')
expected="CLAUDE.md settings.json"
for d in "$REPO"/*/; do
  d=$(basename "$d")
  # plugins/ ships through the repo's marketplace, never a symlink:
  # ~/.claude/plugins is Claude Code's own install cache.
  case "$d" in tests|vendor|node_modules|plugins) continue ;; esac
  expected="$expected $d"
done
for item in $expected; do
  case " $setup_items " in
    *" $item "*) : ;;
    *) err "$item exists in the repo but is missing from ITEMS in scripts/setup.sh" ;;
  esac
  case " $check_items " in
    *" $item "*) : ;;
    *) err "$item exists in the repo but is missing from ITEMS in hooks/symlink-check.sh" ;;
  esac
done
for item in $check_items; do
  case " $expected " in
    *" $item "*) : ;;
    *) err "hooks/symlink-check.sh watches '$item', which no longer exists in the repo" ;;
  esac
done
ok "setup/symlink-check items checked"

echo "== plugin marketplace wiring"
# A plugin folder reaches a machine only when the marketplace lists it and
# settings.json both declares that marketplace and enables the plugin; any one
# missing installs nothing and says nothing.
marketplace="$REPO/.claude-plugin/marketplace.json"
if [ ! -d "$REPO/plugins" ]; then
  ok "no plugins/"
elif ! jq -e . "$marketplace" >/dev/null 2>&1; then
  err ".claude-plugin/marketplace.json is missing or not valid JSON"
else
  mp_name=$(jq -r '.name' "$marketplace")
  jq -e --arg m "$mp_name" '.extraKnownMarketplaces[$m]' "$REPO/settings.json" >/dev/null 2>&1 \
    || err "settings.json extraKnownMarketplaces does not declare '$mp_name'"
  for p in "$REPO"/plugins/*/; do
    p=$(basename "$p")
    manifest="$REPO/plugins/$p/.claude-plugin/plugin.json"
    if [ "$(jq -r '.name' "$manifest" 2>/dev/null)" != "$p" ]; then
      err "plugins/$p/.claude-plugin/plugin.json is missing, invalid, or names another plugin"
    fi
    jq -e --arg n "$p" --arg s "./plugins/$p" '.plugins[] | select(.name == $n and .source == $s)' "$marketplace" >/dev/null 2>&1 \
      || err "plugins/$p is not listed in .claude-plugin/marketplace.json with source ./plugins/$p"
    jq -e --arg k "$p@$mp_name" '.enabledPlugins[$k] == true' "$REPO/settings.json" >/dev/null 2>&1 \
      || err "settings.json enabledPlugins does not enable $p@$mp_name"
  done
  while IFS= read -r src; do
    [ -n "$src" ] || continue
    [ -d "$REPO/$src" ] || err "marketplace.json lists $src, which does not exist in the repo"
  done <<EOF
$(jq -r '.plugins[].source' "$marketplace")
EOF
  ok "plugin marketplace wiring checked"
fi

echo "== skills"
skill_out=$(bash "$REPO/scripts/lint-skills.sh" "$REPO/skills")
skill_rc=$?
while IFS= read -r line; do
  case "$line" in
    FAIL:*) err "${line#FAIL: }" ;;
    ?*) echo "$line" ;;
  esac
done <<EOF
$skill_out
EOF
[ "$skill_rc" -eq 0 ] && ok "skills checked"

echo "== agent frontmatter"
for f in "$REPO"/agents/*.md; do
  rel="${f#"$REPO"/}"
  head -20 "$f" | grep -q '^name:' || err "$rel missing 'name:' frontmatter"
  head -20 "$f" | grep -q '^description:' || err "$rel missing 'description:' frontmatter"
done
ok "agents checked"

echo "== dead slash-command references"
# Slash commands mentioned in the rule files must resolve to a skill, a
# command, or a known built-in/plugin — otherwise the docs promise something
# the config no longer ships.
builtins="config model fast clear help compact sandbox loop goal schedule workflows remember init review security-review code-review simplify verify run fewer-permission-prompts"
mentions=$(grep -ohE '(^|[[:space:]`(])/[a-z][a-z0-9-]+' \
  "$REPO/CLAUDE.md" "$REPO"/rules/*.md "$REPO/README.md" 2>/dev/null \
  | sed 's|.*/||' | sort -u)
while IFS= read -r name; do
  [ -n "$name" ] || continue
  if [ -d "$REPO/skills/$name" ] || [ -f "$REPO/commands/$name.md" ]; then
    continue
  fi
  case " $builtins " in
    *" $name "*) continue ;;
  esac
  err "reference to /$name (in CLAUDE.md / rules/ / README.md) resolves to no skill, command, or known built-in"
done <<EOF
$mentions
EOF
ok "references checked"

echo "== README coverage"
# The README tables are hand-kept, and a hook or skill that is added, renamed or
# removed leaves them wrong without failing anything. Every hook and script is
# named, and the skills row names exactly the skill folders that exist.
for f in "$REPO"/hooks/*.sh "$REPO"/scripts/*.sh; do
  name=$(basename "$f")
  grep -qF "\`$name\`" "$REPO/README.md" || err "README.md does not name ${f#"$REPO"/}"
done
skills_row=$(grep -m1 '^| `skills/` |' "$REPO/README.md")
if [ -z "$skills_row" ]; then
  err "README.md has no skills/ row in the What's inside table"
else
  for d in "$REPO"/skills/*/; do
    name=$(basename "$d")
    # A git-ignored skill folder (licensed per seat, synced) is not part of the repo.
    # Read from .gitignore, not `git check-ignore`: the lint also runs on a copy
    # that has no .git.
    grep -qxF "skills/$name/" "$REPO/.gitignore" 2>/dev/null && continue
    printf '%s' "$skills_row" | grep -qF "\`$name\`" || err "README.md skills row does not name skills/$name"
  done
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ -d "$REPO/skills/$name" ] || err "README.md skills row names \`$name\`, which is not a skill in this repo"
  done <<EOF
$(printf '%s' "$skills_row" | grep -oE '`[a-z][a-z0-9-]+`' | tr -d '`' | sort -u)
EOF
fi
ok "README coverage checked"

echo ""
if [ "$errors" -eq 0 ]; then
  echo "Config lint passed."
  exit 0
fi
echo "Config lint FAILED: $errors problem(s)."
exit 1
