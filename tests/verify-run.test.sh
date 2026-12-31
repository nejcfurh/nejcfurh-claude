#!/usr/bin/env bash
# Regression tests for scripts/verify-run.sh.
#
# The runner turns /verify-done's cached plan into commands: the scoped form of
# each test line in scoped mode, the full form otherwise, every check and test
# line at once. It must refuse a stale or old-format plan rather than run it,
# and it must not report a pass for a runner that found nothing to test.
# Run: bash verify-run.test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# A failed mktemp must never leak this suite's git commands into the real repo.
cd "$(mktemp -d "${TMPDIR:-/tmp}/hooktest-cwd.XXXXXX")" || exit 1
SUT="$SCRIPT_DIR/../scripts/verify-run.sh"
FP="$SCRIPT_DIR/../scripts/verify-plan-fingerprint.sh"

pass=0
fail=0

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
unset VERIFY_DONE_FULL VERIFY_RUN_LOCKED VERIFY_DONE_SLOTS VERIFY_DONE_WAIT \
  VERIFY_DONE_LINES VERIFY_DONE_QOS
# Never take, or wait on, the real machine-wide gate slots.
export VERIFY_LOCK_DIR
VERIFY_LOCK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-locks.XXXXXX") || exit 1

check() { # check <name> <command…> — passes when the command exits 0
  local name="$1"
  shift
  if "$@"; then
    echo "PASS: $name"
    pass=$((pass + 1))
  else
    echo "FAIL: $name"
    fail=$((fail + 1))
  fi
}

repo=$(mktemp -d "${TMPDIR:-/tmp}/hooktest.XXXXXX")
out=$(mktemp -d "${TMPDIR:-/tmp}/hooktest.XXXXXX")
(
  cd "$repo" && git init -q -b main \
    && mkdir -p hooks tests \
    && printf 'echo foo\n' > hooks/foo.sh \
    && for n in foo a b c; do printf 'true\n' > "tests/$n.test.sh"; done \
    && git add -A && git commit -q -m "chore: init" \
    && git checkout -q -b work/topic \
    && echo "# edit" >> hooks/foo.sh
)
plan="$repo/.git/verify-done-plan"

write_plan() { # write_plan <line…> — fingerprint first, then the given lines
  {
    (cd "$repo" && bash "$FP")
    printf '%s\n' "$@"
  } > "$plan"
}

run() { (cd "$repo" && bash "$SUT" --base main "$@" 2>&1); }

T=$'\t'

scoped_substitutes() {
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which${T}printf '%s\\n' {tests} > $out/args"
  run >/dev/null && [ "$(cat "$out/args")" = "tests/foo.test.sh" ] && [ ! -f "$out/which" ]
}
check "scoped mode runs the scoped form with the selected tests" scoped_substitutes

full_uses_full_form() {
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which${T}echo scoped > $out/which"
  run --full >/dev/null && [ "$(cat "$out/which")" = "full" ]
}
check "full mode runs the full form" full_uses_full_form

reports_mode() {
  write_plan "test${T}true${T}true {tests}"
  run | tail -n1 | grep -q 'result=PASS mode=scoped selected=1 total=4'
}
check "last line reports result, mode and selection" reports_mode

files_mapped_drops_counts() {
  write_plan "test${T}true${T}true {files}"
  local o
  o=$(run)
  printf '%s\n' "$o" | tail -n1 | grep -q 'result=PASS mode=scoped$' \
    && printf '%s\n' "$o" | grep -q 'selected by each runner' \
    && ! printf '%s\n' "$o" | grep -q 'selected=0 total='
}
check "a runner-mapped ({files}) line reports no name-mapped counts" files_mapped_drops_counts

passing_test_shows_count() {
  write_plan "test${T}echo '      Tests  36 passed (36)'; echo '   Start at  17:23'; echo '   Duration  1s'; echo"
  # Anchored: the "=== PASS … <command>" line echoes the same text.
  run | grep -q '^ *Tests  36 passed (36)'
}
check "a passing test line shows the runner's count line the tail would cut" passing_test_shows_count

passing_check_stays_short() {
  write_plan "check${T}echo 'Tests 9 noise'; echo a; echo b; echo c"
  ! run | grep -q '^Tests 9 noise'
}
check "a passing check line prints only its tail" passing_check_stays_short

no_scoped_form_runs_full() {
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which"
  run >/dev/null && [ "$(cat "$out/which")" = "full" ]
}
check "a test line with no scoped form runs in full" no_scoped_form_runs_full

empty_selection_skips() {
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which${T}echo scoped {files} > $out/which"
  run | grep -q 'SKIP test (scoped)' && [ ! -f "$out/which" ]
}
check "a scoped line with nothing to run is skipped, not run in full" empty_selection_skips

failing_check_fails() {
  write_plan "check${T}echo lint-broke; exit 1" "test${T}true${T}true {tests}"
  local o
  o=$(run)
  [ $? -eq 1 ] && printf '%s\n' "$o" | grep -q 'lint-broke' \
    && printf '%s\n' "$o" | tail -n1 | grep -q 'result=FAIL'
}
check "a failing check fails the run and prints its output" failing_check_fails

no_tests_found_escalates() {
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which${T}echo 'No test files found'; exit 1"
  local o
  o=$(run)
  [ $? -eq 0 ] && [ "$(cat "$out/which")" = "full" ] \
    && printf '%s\n' "$o" | grep -q 'ESCALATE'
}
check "runner finding no related tests escalates to its full suite" no_tests_found_escalates

zero_tests_pass_fails() {
  rm -f "$out"/*
  write_plan "test${T}echo 'Tests: 0 total'"
  local o
  o=$(run --full)
  [ $? -ne 0 ] && printf '%s\n' "$o" | grep -q 'result=FAIL'
}
check "a full test line that passes with zero tests run fails the gate" zero_tests_pass_fails

zero_tests_exit0_escalates() {
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which${T}echo 'No tests found, exiting with code 0'"
  local o
  o=$(run)
  [ $? -eq 0 ] && [ "$(cat "$out/which")" = "full" ] \
    && printf '%s\n' "$o" | grep -q 'ESCALATE'
}
check "a scoped line that exits 0 with zero tests escalates to its full suite" zero_tests_exit0_escalates

no_affected_tests_escalates() (
  rm -f "$out"/*
  write_plan "test${T}echo full > $out/which${T}echo 'No affected test files found, exiting with code 0'"
  o=$(run)
  [ $? -eq 0 ] && [ "$(cat "$out/which")" = "full" ] \
    && printf '%s\n' "$o" | grep -q 'ESCALATE'
)
check "the 'no affected test files' wording escalates too" no_affected_tests_escalates

second_suite_without_related_tests_stays_scoped() (
  rm -f "$out"/*
  write_plan "test${T}echo unit-full${T}echo '      Tests  12 passed (12)'" \
    "test${T}echo full > $out/which${T}echo 'No affected test files found, exiting with code 0'"
  o=$(run)
  [ $? -eq 0 ] && [ ! -e "$out/which" ] && printf '%s\n' "$o" | grep -q '=== NONE'
)
check "a suite with no related tests stays scoped when another suite tested the change" \
  second_suite_without_related_tests_stays_scoped

second_suite_failing_empty_still_escalates() {
  rm -f "$out"/*
  write_plan "test${T}echo unit-full${T}echo '      Tests  12 passed (12)'" \
    "test${T}echo full > $out/which${T}echo 'No test files found'; exit 1"
  run >/dev/null
  [ "$(cat "$out/which" 2>/dev/null)" = "full" ]
}
check "an empty suite that exits non-zero still escalates beside a tested one" \
  second_suite_failing_empty_still_escalates

counted_tests_pass() {
  rm -f "$out"/*
  write_plan "test${T}echo 'Tests: 3 passed, 3 total'"
  run --full >/dev/null
}
check "a test line that ran tests still passes" counted_tests_pass

setup_runs_first() {
  rm -f "$out"/*
  write_plan "check${T}test -f $out/installed" "setup${T}touch $out/installed"
  run >/dev/null
}
check "setup lines run before every check" setup_runs_first

failing_setup_stops() {
  rm -f "$out"/*
  write_plan "setup${T}exit 1" "check${T}touch $out/ran"
  ! run >/dev/null && [ ! -f "$out/ran" ]
}
check "a failing setup stops before any check" failing_setup_stops

runs_concurrently() {
  write_plan "check${T}sleep 2" "check${T}sleep 2" "test${T}sleep 2"
  local start=$SECONDS
  VERIFY_DONE_LINES=0 run >/dev/null && [ $((SECONDS - start)) -lt 5 ]
}
check "with the line cap off, check and test lines all run concurrently" runs_concurrently

# probe.sh <name>: records its start order and how many probes run at once.
fakebin=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-bin.XXXXXX")
probe="$fakebin/probe.sh"
probe_dir=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-probe.XXXXXX")
cat >"$probe" <<EOF
mkdir -p "$probe_dir/running"
echo "\$1" >>"$probe_dir/order"
touch "$probe_dir/running/\$1"
ls "$probe_dir/running" | wc -l | tr -d ' ' >>"$probe_dir/counts"
sleep 0.5
rm -f "$probe_dir/running/\$1"
EOF
reset_probe() { rm -rf "${probe_dir:?}"/*; }
peak_lines() { sort -n "$probe_dir/counts" | tail -n1; }

default_two_lines() {
  reset_probe
  write_plan "check${T}bash $probe a" "check${T}bash $probe b" "test${T}bash $probe c" "check${T}bash $probe d"
  (unset VERIFY_DONE_LINES; run >/dev/null) && [ "$(wc -l <"$probe_dir/counts" | tr -d ' ')" -eq 4 ] \
    && [ "$(peak_lines)" -eq 2 ]
}
check "by default at most two plan lines run at once, and two do overlap" default_two_lines

one_line_serial() {
  reset_probe
  write_plan "check${T}bash $probe a" "check${T}bash $probe b" "test${T}bash $probe c"
  VERIFY_DONE_LINES=1 run >/dev/null && [ "$(peak_lines)" -eq 1 ]
}
check "VERIFY_DONE_LINES=1 runs the lines one at a time" one_line_serial

zero_lines_all() {
  reset_probe
  write_plan "check${T}bash $probe a" "check${T}bash $probe b" "test${T}bash $probe c"
  VERIFY_DONE_LINES=0 run >/dev/null && [ "$(peak_lines)" -eq 3 ]
}
check "VERIFY_DONE_LINES=0 runs every line at once" zero_lines_all

checks_start_first() {
  reset_probe
  write_plan "test${T}bash $probe t1" "check${T}bash $probe c1" "test${T}bash $probe t2" "check${T}bash $probe c2"
  VERIFY_DONE_LINES=1 run >"$out/order.log" && [ "$(tr '\n' ' ' <"$probe_dir/order")" = "c1 c2 t1 t2 " ] \
    && [ "$(grep '^=== PASS' "$out/order.log" | sed 's/.*probe.sh //' | tr '\n' ' ')" = "t1 c1 t2 c2 " ]
}
check "check lines start before test lines, and output stays in plan order" checks_start_first

bad_lines_refused() {
  reset_probe
  write_plan "check${T}bash $probe a"
  VERIFY_DONE_LINES=two run >"$out/bad.log"
  [ $? -eq 2 ] && grep -q 'VERIFY_DONE_LINES must be a whole number' "$out/bad.log" && [ ! -e "$probe_dir/order" ]
}
check "a non-numeric VERIFY_DONE_LINES is refused before any line runs" bad_lines_refused

# A stand-in taskpolicy that records how it was called, then runs the command.
cat >"$fakebin/taskpolicy" <<EOF
#!/usr/bin/env bash
echo "\$1" >>"$out/taskpolicy-args"
shift
exec "\$@"
EOF
chmod +x "$fakebin/taskpolicy"

qos_background_wraps() {
  rm -f "$out"/*
  write_plan "check${T}touch $out/ran" "test${T}true"
  PATH="$fakebin:$PATH" VERIFY_DONE_QOS=background run >/dev/null && [ -f "$out/ran" ] \
    && [ "$(sort -u "$out/taskpolicy-args")" = "-b" ] && [ "$(wc -l <"$out/taskpolicy-args" | tr -d ' ')" -eq 2 ]
}
check "VERIFY_DONE_QOS=background runs every check and test line under taskpolicy -b" qos_background_wraps

qos_default_normal() {
  rm -f "$out"/*
  write_plan "check${T}touch $out/ran"
  (unset VERIFY_DONE_QOS; PATH="$fakebin:$PATH" run >/dev/null) && [ -f "$out/ran" ] && [ ! -e "$out/taskpolicy-args" ]
}
check "by default lines run at normal QoS, without taskpolicy" qos_default_normal

qos_missing_runs_plain() {
  rm -f "$out"/*
  write_plan "check${T}touch $out/ran"
  local nopolicy
  nopolicy=$(printf '%s' "$PATH" | tr ':' '\n' | grep -vx '/usr/sbin' | paste -sd: -)
  PATH="$nopolicy" VERIFY_DONE_QOS=background run >/dev/null && [ -f "$out/ran" ]
}
check "VERIFY_DONE_QOS=background without taskpolicy runs the line unchanged" qos_missing_runs_plain

bad_qos_refused() {
  rm -f "$out"/*
  write_plan "check${T}touch $out/ran"
  VERIFY_DONE_QOS=low run >"$out/bad.log"
  [ $? -eq 2 ] && grep -q 'VERIFY_DONE_QOS must be normal or background' "$out/bad.log" && [ ! -f "$out/ran" ]
}
check "an unknown VERIFY_DONE_QOS is refused before any line runs" bad_qos_refused

exports_base() {
  rm -f "$out"/*
  write_plan "check${T}printf '%s' \"\$VERIFY_BASE\" > $out/base"
  run >/dev/null && [ "$(cat "$out/base")" = "main" ]
}
check "plan lines see the resolved base as VERIFY_BASE" exports_base

stale_refused() {
  printf 'not-the-fingerprint\ncheck%strue\n' "$T" > "$plan"
  run >/dev/null
  [ $? -eq 3 ]
}
check "stale plan is refused with exit 3" stale_refused

v1_refused() {
  write_plan "bash tests/run-all.sh"
  run >/dev/null
  [ $? -eq 3 ]
}
check "untagged v1 plan is refused with exit 3" v1_refused

missing_refused() {
  rm -f "$plan"
  run >/dev/null
  [ $? -eq 3 ]
}
check "missing plan is refused with exit 3" missing_refused

sibling_plan_reused() (
  wt=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-wt.XXXXXX") && rmdir "$wt"
  (cd "$repo" && git stash -q -u -m t && git worktree add -q -b work/other "$wt" main && git stash pop -q) || return 1
  write_plan "check${T}touch $out/sibling-ran"
  wt_plan="$(cd "$wt" && git rev-parse --absolute-git-dir)/verify-done-plan"
  rm -f "$wt_plan" "$out/sibling-ran"
  (cd "$wt" && bash "$SUT" --base main >/dev/null 2>&1)
  rc=$?
  ok=1
  [ "$rc" -eq 0 ] && [ -f "$out/sibling-ran" ] && cmp -s "$plan" "$wt_plan" && ok=0
  # A sibling plan with another fingerprint is never borrowed.
  printf 'not-the-fingerprint\ncheck%strue\n' "$T" > "$plan"
  rm -f "$wt_plan"
  (cd "$wt" && bash "$SUT" --base main >/dev/null 2>&1)
  [ $? -eq 3 ] && [ ! -f "$wt_plan" ] || ok=1
  (cd "$repo" && git worktree remove --force "$wt")
  exit "$ok"
)
check "a fresh worktree reuses a sibling plan with the same fingerprint, never a stale one" sibling_plan_reused

gate_busy() {
  rm -f "$out"/*
  write_plan "check${T}touch $out/ran"
  sleep 60 &
  local holder=$!
  mkdir -p "$VERIFY_LOCK_DIR/gate/slot-1"
  echo "$holder" >"$VERIFY_LOCK_DIR/gate/slot-1/pid"
  local o rc
  o=$(VERIFY_DONE_SLOTS=1 VERIFY_DONE_WAIT=0 run)
  rc=$?
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  rm -rf "$VERIFY_LOCK_DIR/gate"
  [ "$rc" -eq 75 ] && [ ! -f "$out/ran" ] \
    && printf '%s\n' "$o" | tail -n1 | grep -q 'result=BUSY'
}
check "a run finding every gate slot taken reports BUSY and runs nothing" gate_busy

gate_slot_released() {
  write_plan "check${T}true"
  VERIFY_DONE_SLOTS=1 VERIFY_DONE_WAIT=0 run >/dev/null \
    && VERIFY_DONE_SLOTS=1 VERIFY_DONE_WAIT=0 run >/dev/null \
    && [ -z "$(ls -A "$VERIFY_LOCK_DIR/gate")" ]
}
check "a finished run frees its gate slot" gate_slot_released

lines_not_locked_again() {
  rm -f "$out"/*
  write_plan "check${T}printf '%s' \"\$VERIFY_RUN_LOCKED\" > $out/locked"
  VERIFY_DONE_SLOTS=1 run >/dev/null && [ "$(cat "$out/locked")" = "1" ]
}
check "plan lines run inside the slot, marked as already locked" lines_not_locked_again

stale_not_delayed() {
  printf 'not-the-fingerprint\ncheck%strue\n' "$T" > "$plan"
  sleep 60 &
  local holder=$!
  mkdir -p "$VERIFY_LOCK_DIR/gate/slot-1"
  echo "$holder" >"$VERIFY_LOCK_DIR/gate/slot-1/pid"
  VERIFY_DONE_SLOTS=1 VERIFY_DONE_WAIT=30 run >/dev/null
  local rc=$?
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  rm -rf "$VERIFY_LOCK_DIR/gate"
  [ "$rc" -eq 3 ]
}
check "a stale plan is refused at once, without waiting for a slot" stale_not_delayed

# --- Guarded lines and VERIFY_CHANGED_FILES ---
# Each case gets its own repository, one branch off main with db/schema.sql
# and tests/a.test.sh, and a plan whose one line runs only when a db/ path
# changed: the guard shape SKILL.md tells plan authors to write.
guard_repos=()
guard_setup() { # guard_setup — sets $repo and $plan to a fresh repository
  repo=$(mktemp -d "${TMPDIR:-/tmp}/hooktest-guard.XXXXXX") || return 1
  guard_repos+=("$repo")
  plan="$repo/.git/verify-done-plan"
  (
    cd "$repo" && git init -q -b main \
      && mkdir -p db tests \
      && printf 'create table t (id int);\n' > db/schema.sql \
      && printf 'true\n' > tests/a.test.sh \
      && git add -A && git commit -q -m "chore: init" \
      && git checkout -q -b work/topic
  ) || return 1
  rm -f "$out"/*
  write_plan "check${T}if grep -qE '^db/' \"\$VERIFY_CHANGED_FILES\"; then cp \"\$VERIFY_CHANGED_FILES\" $out/list; else echo skipped; fi"
}
ran() { [ -f "$out/list" ]; }

guard_sees_unstaged() {
  local repo plan
  guard_setup || return 1
  echo "-- edit" >> "$repo/db/schema.sql"
  run >/dev/null && ran && [ "$(cat "$out/list")" = "db/schema.sql" ]
}
check "a guard line sees an unstaged edit to a matching path" guard_sees_unstaged

guard_sees_staged_and_untracked() {
  local repo plan
  guard_setup || return 1
  printf 'x\n' > "$repo/db/staged.sql" && git -C "$repo" add db/staged.sql
  printf 'x\n' > "$repo/db/untracked.sql"
  run >/dev/null && ran \
    && grep -qx 'db/staged.sql' "$out/list" && grep -qx 'db/untracked.sql' "$out/list"
}
check "a guard line sees staged and untracked matching paths" guard_sees_staged_and_untracked

guard_same_before_and_after_commit() {
  local repo plan
  guard_setup || return 1
  echo "-- edit" >> "$repo/db/schema.sql"
  run >/dev/null && ran || return 1
  rm -f "$out/list"
  git -C "$repo" commit -q -am "feat: edit schema" || return 1
  run >/dev/null && ran && [ "$(cat "$out/list")" = "db/schema.sql" ]
}
check "a guard line runs both before and after the commit" guard_same_before_and_after_commit

guard_skips_unmatched() {
  local repo plan
  guard_setup || return 1
  echo "# edit" >> "$repo/tests/a.test.sh"
  run >/dev/null && ! ran
}
check "a guard line skips when no matching path changed" guard_skips_unmatched

guard_list_on_forced_full() {
  local repo plan
  guard_setup || return 1
  echo "-- edit" >> "$repo/db/schema.sql"
  run --full | grep -q 'result=PASS mode=full' && ran && [ "$(cat "$out/list")" = "db/schema.sql" ]
}
check "a forced full run still lists only the changed files" guard_list_on_forced_full

guard_no_merge_base_lists_all() {
  local repo plan
  guard_setup || return 1
  git -C "$repo" checkout -q --orphan unrelated && git -C "$repo" commit -q -m "chore: unrelated" \
    && git -C "$repo" checkout -q work/topic || return 1
  (cd "$repo" && bash "$SUT" --base unrelated 2>&1) >"$out/run.log"
  ran && grep -qx 'db/schema.sql' "$out/list" && grep -qx 'tests/a.test.sh' "$out/list" \
    && grep -q 'guarded lines see every file as changed' "$out/run.log"
}
check "without a merge-base every file counts as changed, so guards run" guard_no_merge_base_lists_all

list_removed_after_run() {
  local repo plan
  guard_setup || return 1
  write_plan "check${T}printf '%s' \"\$VERIFY_CHANGED_FILES\" > $out/path"
  run >/dev/null && [ -n "$(cat "$out/path")" ] && [ ! -e "$(cat "$out/path")" ]
}
check "the changed-files list is removed when the run ends" list_removed_after_run

# --- Duration history ---
# One line per check that ran, under the repository's name even from a linked
# worktree, and never a reason for the run itself to fail.
hist="$out/durations.tsv"
today=$(date +%Y-%m-%d)

history_one_line_per_check() {
  rm -f "$out"/*
  write_plan "check${T}sleep 1" "check${T}exit 1" "test${T}echo full${T}echo scoped {files}"
  VERIFY_RUN_HISTORY_FILE="$hist" run >/dev/null
  local name
  name=$(basename "$repo")
  [ "$(wc -l <"$hist" | tr -d ' ')" = 2 ] \
    && head -1 "$hist" | grep -qE "^$today$T$name${T}check: sleep 1${T}[1-9][0-9]*${T}PASS\$" \
    && tail -1 "$hist" | grep -qE "^$today$T$name${T}check: exit 1${T}[0-9]+${T}FAIL\$"
}
check "each check that ran adds date, repo, label, seconds and result; a skipped one adds none" history_one_line_per_check

history_names_the_plan_command() {
  rm -f "$out"/*
  write_plan "test${T}echo suite${T}echo {tests}"
  VERIFY_RUN_HISTORY_FILE="$hist" run >/dev/null
  [ "$(cut -f3 "$hist")" = "test (scoped): echo suite" ]
}
check "a scoped test is recorded under its plan command, not its expanded file list" history_names_the_plan_command

history_default_shared_by_worktrees() (
  guard_setup || exit 1
  wt="$out/linked-worktree"
  git -C "$repo" worktree add -q -b work/linked "$wt" main || exit 1
  write_plan "check${T}true"
  run >/dev/null
  (cd "$wt" && bash "$SUT" --base main >/dev/null 2>&1)
  got=$(cut -f2 "$repo/.git/verify-run-history.tsv")
  git -C "$repo" worktree remove --force "$wt"
  [ "$got" = "$(basename "$repo")"$'\n'"$(basename "$repo")" ]
)
check "by default a repository and its worktrees share one history in the git directory" history_default_shared_by_worktrees

# macOS git warns with a random file name per call when the sandbox denies its
# xcrun cache, which happens under a HOME that has no cache yet.
comparable() { sed -e '/xcrun_db/d' -e 's/([0-9]*s)//'; }
history_failure_is_harmless() {
  local repo plan with without
  guard_setup || return 1
  : >"$out/a-file"
  write_plan "check${T}true"
  without=$(VERIFY_RUN_HISTORY_FILE="$hist" run | comparable) || return 1
  with=$(VERIFY_RUN_HISTORY_FILE="$out/a-file/durations.tsv" run) || return 1
  [ "$(printf '%s\n' "$with" | comparable)" = "$without" ] || return 1
  with=$(VERIFY_RUN_HISTORY_FILE="$out" run) || return 1
  [ "$(printf '%s\n' "$with" | comparable)" = "$without" ]
}
check "a history that cannot be written changes neither the result nor the output" history_failure_is_harmless

rm -rf "${guard_repos[@]}"
rm -rf "$repo" "$out" "$VERIFY_LOCK_DIR" "$probe_dir" "$fakebin"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
