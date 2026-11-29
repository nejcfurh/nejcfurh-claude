---
name: review-pr
description: Structured pull-request review with severity-classified findings, a re-review reconciliation pass, and an APPROVE/REQUEST CHANGES verdict. Invoke when the user says "review this PR", "code review", or provides a PR number or GitHub PR URL — this skill owns PR review. For uncommitted or staged working-tree changes, or a deep TypeScript/React/React Native audit of specific files, use `/review-code`.
---

Review PR: $ARGUMENTS

## 1. Fetch the PR

Use `gh`: `gh pr view <ref> --comments` for description and discussion, `gh pr diff <ref>` for the diff. Note the stated intent — you'll judge the diff against it.

If the PR links a ticket or issue, read it and judge the diff against its **requirements** — they are the source of truth for the objective. The ticket's proposed solution is only a suggestion; don't penalize the PR for taking a different but valid approach.

Read the repo's `CLAUDE.md` and, if present, `REVIEW.md` (root, and in the directories the diff touches). `REVIEW.md` is where code owners say what matters in their area: what counts as a failure, paths to ignore, what not to nitpick. Follow it over this skill's defaults; do not review an ignored path.

**Set the risk tier from the change, not the author.** High: auth, billing and payments, CI workflow files, release, installer or auto-update code, migrations, and any path `REVIEW.md` or CODEOWNERS marks sensitive. Low: docs, copy, tests only, comments. Everything else is standard. A low-tier diff gets a quick pass for real bugs; a high-tier diff gets every dimension of the checklist and the specialist pass in step 5. State the tier and the reason in the review header.

## 2. Read beyond the diff

Diff hunks alone can't establish correctness. Read enough surrounding code to judge each change in context: the full function/module being modified, callers of changed signatures, related tests. Check out the branch locally if that's easier.

Judge the change as part of the system: does it fit the existing design, and does it break a caller, a consumer or a contract outside the diff? **For a bug-fix PR, find the root cause yourself** and compare: a fix that removes the symptom but leaves the cause is an ISSUE, and the finding names the cause.

Read the PR's evidence (test output, commands run, screenshots). Evidence that does not exercise the changed path is not evidence; say so.

## 3. Bug hunt with `/code-review`, then the checklist

Invoke the built-in `/code-review` skill (Skill tool) on the PR for the correctness hunt. It runs several reviewer agents in parallel and votes on each finding. Pick the level from the risk tier: `low` for a low tier, `medium` for standard, `high` for high (args such as `medium <pr-number>`). Never pass `max` or `ultra` unless the user asks, and never `--comment` or `--fix`: this review posts and edits nothing.

Map its findings into this skill's buckets: `important` → BLOCKER or ISSUE by impact, `nit` → NIT, `pre_existing` → the PRE-EXISTING tag. Re-read the cited lines before you adopt each one; a finding you cannot confirm is dropped or asked as a question.

Then work through `./checklist.md` (in this skill's directory) dimension by dimension for what the bug hunt does not cover: scope, tests, type safety, project conventions and docs, readability.

## 4. Classify every finding

Each finding gets a severity, a `file:line` reference, and a concrete rationale (why it's a problem, ideally with the fix):

- **BLOCKER** — must fix before merge: bugs, security holes, data loss, broken behavior.
- **ISSUE** — should fix: real problems that won't corrupt anything today.
- **SUGGESTION** — consider: better approaches, worthwhile simplifications.
- **NIT** — style and polish; never blocks.
- **PRAISE** — call out genuinely good work; reviews aren't only for faults.

No vague findings — "this looks fragile" is not a finding; "file.ts:42 — `items[0]` throws on empty array; guard or use `.at(0)`" is. Never guess a filename or line: cite only what you read.

**Mark pre-existing defects.** A real bug in lines the PR did not introduce (check with `git blame` or the diff) gets the tag **PRE-EXISTING** beside its severity. It does not count toward the verdict, and the author may fix it or ticket it. Do not let old code pull a PR into REQUEST CHANGES.

**Name the class, not only the line.** When a defect can repeat (an unguarded index, a missing `await`, an unescaped value), grep the diff for the same pattern and name the class with every location. The author fixes all of them in one round, not one per review cycle.

**Verify before you report.** For each BLOCKER and ISSUE, re-read the cited lines and the code path to its end (the guard is often in the caller or behind an early return). Where the claim is cheap to exercise (a pure function, a parser, a test), run it. Drop a finding you cannot confirm, or phrase it as a question. A false BLOCKER costs an agent author a full commit-and-review cycle.

Ask of every change: **what must already be true outside this diff for this to be safe in production?** A migration or backfill that must run first, deploy ordering, a feature flag, an env var, a session refresh. If verifiable from the diff (e.g. whether the migration file is actually included), verify it there and report the result. If not, and the PR doesn't establish the precondition, that's a finding — state exactly what a human must verify before merge.

## 5. Specialist passes

For diffs heavy in a specialist domain, offer to spawn the matching subagent: `frontend-staff-engineer` (React/RN/Next.js UI), `backend-staff-engineer` (API/services), `cybersecurity-expert` (auth, input handling, crypto), `database-master` (schema, migrations, queries). Merge their findings into your severity buckets.

## 6. Re-reviews

If a prior review of this PR exists (yours or another reviewer's), treat its BLOCKER/ISSUE findings as a checklist and reconcile each against the current state:

- **Fixed** — correctly addressed. Confirm it; don't re-list it as a finding.
- **Still open** — persists or only partially addressed. Re-flag at its original severity.
- **Accepted** — a human explicitly acknowledged the risk in a reply. Don't re-flag it.
- **No longer applicable** — the code or requirement changed. Note it briefly.

Then surface anything new since the last review with the same strictness. Suggestions and nits are not carried forward as a checklist.

**The review must converge.** Count the prior review rounds on this PR.

- From the **third** round on, review only the diff since the last reviewed commit (`git diff <last-reviewed-sha>..HEAD`), plus the reconciliation above. Do not re-read unchanged code for new findings; a new finding there is usually old code, so it is PRE-EXISTING.
- Never re-report a finding already raised, accepted or dismissed with a reason.
- If the same area still has open BLOCKERs or ISSUEs after **three** rounds, stop listing line fixes. Say the approach needs a rethink, and name what keeps failing.

## 7. Verdict

End with:

- A one-line count: `N blockers, N issues, N suggestions, N nits (N pre-existing)`. With no findings, say so plainly: "No issues found."
- **Verdict: APPROVE** (no blockers, issues acceptable or absent) or **Verdict: REQUEST CHANGES** (any blocker, or issues that must be addressed). PRE-EXISTING findings do not change the verdict.
- All findings grouped by severity, blockers first.
- **What this review could not check**: one line naming the paths, runtime behaviour or environments not exercised (for example: "migration not run", "UI not rendered"). Never leave it empty on a standard or high tier.
- On a **high** tier, state that this verdict is not a human approval and name what a human must audit before merge.
- If one finding class recurs across this PR's rounds or across PRs you have reviewed in this repo, say where to fix it at the source: a lint rule, a `CLAUDE.md` or `REVIEW.md` line, or a skill.
