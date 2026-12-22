# The verify-done check plan

Read this only when `verify-run.sh` exits 3: the plan is missing, stale, or in an old format. It holds the plan format and the discovery rules.

Plan format — line 1 is the fingerprint; every other line is tab-separated and tagged:

```
setup<TAB><command>                       install steps; run first, one at a time
check<TAB><command>                       lint, typecheck, build, …; always full
test<TAB><full command>[<TAB><scoped command>]
```

Commands run from the repository root. Use `cd <relative dir> && …` for a subdirectory, never an absolute path. `check` and `test` lines run **concurrently**, two at a time (`VERIFY_DONE_LINES`), so one line = one CI job. Steps that share state go on one line, joined with `&&`: steps within one CI job, jobs writing the same build output, and jobs needing the same database or container on this machine.

A line that uses a fixed-port service on this machine (a database or container every worktree shares) runs under `"$HOME/.claude/scripts/verify-lock.sh" <service> -- <command>`, so only one session uses it at a time. Two sessions migrating, resetting and testing one database at once produce failures and passes that say nothing about either branch. Wrap the whole line, setup steps included: `"$HOME/.claude/scripts/verify-lock.sh" app-db -- bash -c '<setup> && <tests>'`.

A scoped command names its inputs with placeholders:

- `{tests}` — the selected test files (shell `*.test.sh` suites, pytest `test_*.py` / `*_test.py`).
- `{files}` — the changed JS/TS-family files, for the runner's own import-graph mapping.

Per runner:

| Runner | full | scoped |
| --- | --- | --- |
| vitest | `pnpm vitest run --maxWorkers=4` | `pnpm vitest related --run --maxWorkers=4 {files}` |
| jest | `npx jest --maxWorkers=4` | `npx jest --maxWorkers=4 --findRelatedTests {files}` |
| pytest | `pytest` (add `-n 4` only if pytest-xdist is already installed) | `pytest {tests}` |
| shell suites (this config repo) | `bash tests/run-all.sh` | `bash tests/run-all.sh {tests}` |

Cap test workers at 4 on both forms, unless the project's own config already sets a lower cap. Several sessions gate on one machine at once, and an uncapped runner takes a worker per core in each of them. Measured on a 2,000-file vitest suite: the same wall time as uncapped, with 42% less CPU.

Use the project's real script and package manager, not these literals. Never add `--passWithNoTests` to a scoped form: when the runner reports no related tests, `verify-run.sh` runs that line's full form instead, unless another test line already ran tests for the change. Leave the scoped form out when the runner cannot take a file subset, or runs from a subdirectory and cannot take repo-root paths. That line then always runs in full.

Discovery:

- Read `.github/workflows/*.yml` and find every check job: lint, typecheck, tests, build, formatting, anything else.
- Read `package.json` scripts to resolve what each CI step actually executes.
- Detect the package manager from the lockfile (`package-lock.json` → npm, `yarn.lock` → yarn, `pnpm-lock.yaml` → pnpm, `bun.lockb`/`bun.lock` → bun). Never assume npm.
- Do NOT invent checks. If CI doesn't run a formatter, don't run one. If there is no CI config, fall back to the obvious package.json scripts (`lint`, `typecheck`, `test`, `build`) and say you did so.
- Read the project's own instructions (its CLAUDE.md, AGENTS.md) before writing the plan. A check they say not to run locally (a production build, a full e2e suite) stays out of the plan, however CI runs it; the verdict then names it as left to CI. The project knows what its machine can afford; CI is the gate for what it excludes.
- A suite that cannot run in full locally (it needs shared infrastructure, or the project says not to) still gets a subset — pick it by import graph from the changed source (`vitest related --run {files}`, `jest --findRelatedTests {files}`, with that suite's config), never by which test files changed. An unchanged test that asserts the exact shape of a type the branch extended is the failure this catches; selecting changed test files skips it and CI fails it.
- A suite that needs a database or container (an integration suite) gets a scoped form too: its setup steps, then the import-graph subset with that suite's config (`… && npx vitest related --run --maxWorkers=4 --config <its config> {files}`), all under `verify-lock.sh`. Changes the import graph cannot see reach every test in such a suite: migrations and schema files, its seed or baseline scripts, its compose file, its setup file and config. The scoped form greps `"$VERIFY_CHANGED_FILES"` for those paths first and runs the full suite when one matches. Drop test files from the list before that grep (`grep -vE '\.(test|spec)\.' "$VERIFY_CHANGED_FILES" | grep -qE '<paths>'`): a helper folder often holds unit tests too, and one new test there otherwise runs every integration test.
- Read each job's trigger too (`on:` branches and `paths`, job-level `if:`). A job CI runs only for some changes gets a guarded plan line: run it only when a line of `"$VERIFY_CHANGED_FILES"` matches its `paths` for the event the branch will use (`grep -qE '<paths as a regex>' "$VERIFY_CHANGED_FILES"`), and otherwise print that it was skipped and why. `<base>` is the branch's PR base: for a stacked branch that is the branch below it, not trunk, because CI's path filter sees only the PR's own changed files — diffing a stacked branch against trunk re-triggers the tier for the commits below it. Never cache a path-filtered job unconditionally — it blocks pushes CI would never block, and a job that needs shared local infrastructure (a database, a container stack) fails there for reasons that have nothing to do with the branch.
- Never write a guard as `git diff "$VERIFY_BASE"...HEAD` or with a branch name. That diff sees commits only, so a gate run before the commit skips the line and the run after it does not. `verify-run.sh` writes every file changed against the PR base it resolved (from `--base`, or the detected parent) to the file `$VERIFY_CHANGED_FILES` names: committed, staged, unstaged and untracked, one path per line. A stacked branch's list holds only its own changes. Every plan line also sees that base as `$VERIFY_BASE`.
- Install steps (`npm ci`, `pnpm install --frozen-lockfile`, …) exist because CI runners start empty. Make them `setup` lines and guard them: skip when the installed tree already matches the lockfile, and when `node_modules` is a symlink shared between worktrees, fail with a message instead of reinstalling, since a reinstall there replaces the tree every other checkout uses.

Write the cache: the fingerprint as line 1, then the tagged lines.
