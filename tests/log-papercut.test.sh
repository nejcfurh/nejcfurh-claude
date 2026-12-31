#!/usr/bin/env bash
# Regression tests for scripts/log-papercut.sh — the writer behind the
# log-papercut skill. Each report must stay one six-field TSV line.
# Run: bash log-papercut.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../scripts/log-papercut.sh"
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1

pass=0
fail=0

check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 — expected '$2', got '$3'"
    fail=$((fail + 1))
  fi
}

today=$(date +%Y-%m-%d)
hist="$(mktemp -d "${TMPDIR:-/tmp}/papercut.XXXXXX")/state/papercuts.tsv"
export PAPERCUT_HISTORY_FILE="$hist"

out=$(bash "$SUT" "zsh gate" "grep --include=*.ts" "runs" "blocked" "quote the glob")
check "exit 0 on a valid report" "0" "$?"
check "line has date and five fields" "$today	zsh gate	grep --include=*.ts	runs	blocked	quote the glob" "$(tail -1 "$hist")"
check "prints what it wrote" "logged: $today	zsh gate	grep --include=*.ts	runs	blocked	quote the glob" "$out"

bash "$SUT" "tool" "a	b" "line1
line2" "x" "y" >/dev/null
check "tabs and newlines become spaces" "6" "$(tail -1 "$hist" | awk -F'\t' '{print NF}')"
check "report stays on one line" "2" "$(wc -l <"$hist" | tr -d ' ')"

long=$(printf 'x%.0s' $(seq 1 400))
bash "$SUT" "tool" "$long" "e" "h" "f" >/dev/null
check "fields are cut to 300 chars" "300" "$(tail -1 "$hist" | cut -f3 | tr -d '\n' | wc -c | tr -d ' ')"

n=$(wc -l <"$hist" | tr -d ' ')
bash "$SUT" "only" "four" "args" "here" 2>/dev/null
check "wrong argument count exits 2" "2" "$?"
bash "$SUT" "tool" "  " "e" "h" "f" 2>/dev/null
check "blank field exits 2" "2" "$?"
check "rejected reports write nothing" "$n" "$(wc -l <"$hist" | tr -d ' ')"

# A denied write must say so and name the way out, never report a logged line.
: >"$(dirname "$hist")/a-file"
for blocked in "$(dirname "$hist")" "$(dirname "$hist")/a-file/papercuts.tsv"; do
  out=$(PAPERCUT_HISTORY_FILE="$blocked" bash "$SUT" "tool" "t" "e" "h" "f" 2>"$PWD/err")
  check "unwritable history exits 1" "1" "$?"
  check "unwritable history does not claim to have logged" "" "$out"
  check "unwritable history says to turn the sandbox off" "1" "$(grep -c 'not logged, cannot write .* with the sandbox off' "$PWD/err")"
done

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
