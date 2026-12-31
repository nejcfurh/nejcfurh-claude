---
name: verify-done
description: Run the project's real quality gate — the checks CI runs, with the tests scoped to the changed files unless the diff needs the full suite — and report whether this work is done, recording the READY marker the push gate requires. Invoke via /verify-done before pushing any branch; `/verify-done full` forces the full suite.
---

Run the project's real quality gate — the checks CI runs — and report whether this work is done.

Tests run **scoped** by default: only the tests related to the files this branch changes. They run **full** when an edited file can reach tests that are not named after it, or when asked (`/verify-done full`, or `VERIFY_DONE_FULL=1`). Every other check (lint, typecheck, build, …) always runs in full. CI still runs the full suite on the PR; a scoped READY says less than a full one, and the verdict must say which it is.

## 1. The check plan

The plan is cached, because discovery is the expensive step and its inputs are rarely edited:

- Run `"$HOME/.claude/scripts/verify-plan-fingerprint.sh"` (hashes CI workflows, package manifests, lockfiles, and the plan format version).
- If `"$(git rev-parse --git-dir)/verify-done-plan"` exists and its first line equals that fingerprint, go to step 2. `verify-run.sh` re-checks this and exits 3 when the plan is missing, stale, or in the old untagged format — then discover and rewrite it.

When the plan file is missing, its first line differs, or `verify-run.sh` exits 3, read [PLAN.md](./PLAN.md) beside this file: it holds the plan format and the discovery rules. Discover the checks, write the plan, then go to step 2. With a current plan, do not read it.

## 2. Run the checks

Run `"$HOME/.claude/scripts/verify-run.sh"` (add `--full` for `/verify-done full`; add `--base origin/<branch>` when the PR base is not what `detect-parent-branch.sh` finds), with the Bash timeout at 600000. It:

- waits for one of 2 machine-wide gate slots, so parallel sessions do not all run at once. After 240 s it ends with `verify-run: result=BUSY` (exit 75): run it again once another session's gate has finished. BUSY is not a verdict;
- calls `verify-scope.sh` to pick the mode, and prints the mode and the reason;
- runs `setup` lines one at a time, then the `check` and `test` lines, at most `$VERIFY_DONE_LINES` at once (default 2, `0` = all), `check` lines first, with output buffered and printed in plan order. `VERIFY_DONE_QOS=background` runs them under `taskpolicy -b` (macOS efficiency cores; slower, and timing-sensitive tests may fail);
- prints the full output of every failing line, and only the tail of each passing one, plus a passing test line's count line (`Tests  36 passed`) when the tail would cut it;
- ends with `verify-run: result=PASS|FAIL mode=scoped|full [selected=N total=M]`. The counts cover `{tests}` lines only; a scoped run whose test lines all use `{files}` omits them, and the runner's own count line is the evidence that tests ran.

The run goes **full** when any changed file is:

- a CI config file (`.github/workflows/*` and the like);
- a package manifest or lockfile (`package.json`, `*.lock`, `pyproject.toml`, `go.mod`, …) or a runtime-version pin;
- test or build config (`tsconfig*.json`, `vitest.config.*`, `jest.config.*`, `babel.config.*`, `conftest.py`, `pytest.ini`, …);
- test infrastructure (`__mocks__/`, `fixtures/`, test helpers, and any non-test file inside a test directory, such as `tests/run-all.sh`);
- a code file with no related test (no test named after it, none naming it, none for a script that sources it);
- a new code file that is not JS/TS, or a new JS/TS file in a repo where no directory-scanning test can be found. A new JS/TS file otherwise stays scoped: its runner maps the import graph, and every test that lists a directory instead of importing it (`readdir`, `glob`, `git ls-files`, or a helper in a test directory that does) is added to `{files}`.

It also goes full when there is no merge-base with the PR base, when nothing differs from the base, and when the selection is half the test files or more. Docs nobody's test reads (Markdown, images) and deleted files nothing references need no tests and do not escalate.

Any failing line is a failure. Report the failing command and its error output. "Tests pass except one flaky one" is NOT READY.

## 3. Report state

After checks (pass or fail):

- `git status` — list uncommitted changes and untracked files.
- Summarize what changed this session: files touched and a one-line description of each meaningful change (use `git diff --stat` and session context).

## 4. Verdict

End with one of these, always naming the mode — **READY (scoped: N of M test files — <reason>)** or **READY (full — <reason>)**:

- **READY** — all checks pass AND the tracked tree is clean (everything committed). Only this verdict is push-ready.
- **READY TO COMMIT** — all checks pass, but tracked changes are uncommitted. A push publishes commits, not the working tree, so this pass does not certify a push: commit the exact tree the checks ran on, then record (below). Untracked files need an explanation but don't force this verdict — they never alter the pushed commit.
- **NOT READY** — name exactly what's blocking: the failed check, or unexplained uncommitted/untracked files.

## 5. Record the verdict

The pre-push-verify-gate hook blocks pushes without a fresh READY marker — record the verdict so the gate reflects reality:

- **READY** → run `"$HOME/.claude/scripts/record-verify-pass.sh" --mode <scoped|full>` with the mode `verify-run.sh` reported on its last line. It writes the marker only for a clean tracked tree and refuses otherwise. A refusal means the verdict was actually READY TO COMMIT; never write the marker by hand to get around it.
- **READY TO COMMIT** → commit, then run the recorder — but only if nothing except the commit itself touched the tree since the checks passed; the committed content is then exactly what was checked. If anything else changed the tree (formatter, codegen, install), re-run the checks first. A scoped selection was computed from the changed files, and committing them does not alter the set.
- **NOT READY** → run `"$HOME/.claude/scripts/record-verify-pass.sh" --clear`

The marker records the exact commit you verified (line 1, the HEAD SHA) and the mode (line 2, `mode=scoped|full`). The gate trusts it only while HEAD still matches, so a later commit, amend, or rebase invalidates it — re-run /verify-done and re-record after any of those. Do not write the marker on a NOT READY verdict for any reason — the marker IS the READY verdict. Any Write/Edit after recording also deletes it automatically.

Record the marker as its **own** Bash command, then push separately — PreToolUse gates run before a command executes, so a marker written in the same command as the push does not exist yet when the gate checks for it.
