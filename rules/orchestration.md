# Orchestration

**When to apply:** deciding how to structure a multi-step task — one linear pass, a delegated subagent, a loop, or a fan-out Workflow graph.

## The primitives, by shape of work

- **Subagent (Agent tool)** — one deep delegate carrying its own context. Substantial single-domain work: a focused refactor, a specialist review. One head, sequential.
- **`/loop`, `/goal`** — the *same* task repeated over time or until a stop condition. Temporal, not parallel (Loops, CLAUDE.md).
- **Workflow** — one *wide* fan-out within a turn: subagents run by a plain-JS script whose control flow costs zero model tokens. Nodes think; edges carry data.

Pick by shape, not size. Steps that each read the previous step's output stay linear; independent steps are the only place a Workflow pays off. If no variable crosses from one step into the next, there is no dependency and the wait is wasted.

## Long-running local processes

A process meant to outlive a turn (a dev server) must not be a harness-tracked background task: those get reaped, with anything mid-flight. Launch it detached (`nohup … & disown`), or hand the user the command for their shell.

If one dies unexplained, diagnose before an identical restart, which costs the user whatever was in flight a second time. A clean shutdown in the log means it was signalled, not that it crashed; processes dying in pairs point at an external sweep, not the app.

**A process you did not start is not yours to restart — find out whether you can before you stop it.** It may need an environment, flag or working directory that no longer exists, invisible while it runs; if it will not come back, you broke something that worked. Establish the exact restart command and everything it needs first, and prefer the narrower fix (a stale cache or artifact can usually be invalidated without stopping anything). Say you are about to stop it; if it will not restart, say so at once.

**Stop a named process, never a pattern.** `pkill -f` on a framework or runtime name catches every sibling on that tooling (other projects, other ports, work nobody asked you to touch) and reports the same success either way. Resolve the port to a pid, signal that, then confirm what still listens.

Before reporting a service down, check the **port**, not the process name: `lsof -nP -iTCP:<port> -sTCP:LISTEN`, or curl its status endpoint. Metro, Vite and friends run under `node` with argv that rarely holds the word you searched, so a `pgrep` miss misreads as "not running". A listening port is not proof it is *your* app (another project's dev server answers on the conventional port too): confirm identity from the response (a title, a known route, a health payload) before testing against it.

## When a Workflow earns its cost

Only when the work is genuinely wide or needs structural confidence:

- **Breadth** — N independent items (files, routes, sources) each needing the same bounded job, more than one context can hold.
- **Gated verification** — findings worth confirming with independent skeptics before they reach the answer.
- **Unknown-size discovery** — a sweep that loops until K consecutive rounds surface nothing new.

**Not** when the steps are a true dependency chain, a single agent handles it, "done" is a pure judgment call with no machine-checkable gate, or the task is trivial. A graph where every edge is an agent pays rent on its plumbing: flatten/dedupe/filter is `results.flatMap(...)` and a `Set`, not an agent.

## Opt-in is mandatory

The Workflow tool description defines opt-in. Once opted in, declare max agents up front, expand no scope, and escalate instead of retrying harder.

## Orchestrator sessions

**A new session in any repo or folder is the orchestrator for that work.** Every new ask runs in a nested session opened with `start_session`, never in the orchestrator, except a read-only check a handful of calls settle (a lookup, a first measurement of a reported symptom). A check against a connector's data (PostHog, Sentry, a database, an analytics or error-tracking service), a figures audit, or any ask of unknown scope at the first call is never that exception: it gets a session before the first query. Open it at once with `initiation: "user_asked"`: this rule is the user's standing request, so no "offer" card. Always pass `model` and `effort`; omitted, they inherit the orchestrator's Fable 5.2 at `high`. `claude-opus-5-5` `high` for design-heavy or ambiguous asks, `medium` for a well-specified build; `claude-sonnet-5-5` `high` for mechanical or read-only ones. The orchestrator runs at `high`: `start_session` caps effort at its own, and a `set_session_effort` raise always prompts (no allow rule removes it). Writers use `use_worktree: true`. The orchestrator briefs, tracks, checks each result against its diff, and reports:

- **Progress**: one line per session, its link and state.
- **To do**: one short imperative line per item, the user's actions first. Nothing else.

**A brief whose result depends on something slow outside the child (CI, a preview build, a deploy) tells it to wait in the same turn** and finish the check: Monitor with an until-loop, or an unsandboxed background Bash until-loop when the wait calls a CLI whose login the sandboxed Monitor cannot read. A child that ends its turn to wait reports "waiting" as its result, and the orchestrator has to prompt it again. Exception: when the child turns on the app's PR monitor (Auto-fix), the monitor's event is the wait and polling CI on top of it is forbidden; the brief says so instead of asking for a loop.

**A brief marks the source of every scope item**: the ticket, the user's own words, or the orchestrator's recommendation. An unlabelled recommendation reads to the child as a decision, and outlives the decision that later overrides it. The child builds only the first two, and asks before building an unlabelled item that contradicts the ticket.

**Rebuild both for each report from the owning system** (the forge's PR state, each session's latest report), never from the last report. The user drives children directly: a PR listed "to review" may have merged hours ago, and "do X before merging Y" outlives Y.

## Sibling sessions

**A claim is checked per step, not once per session.** Where sessions share a plan, re-read the linked sessions and the shared notes folder before each step, and before fixing shared state such as a red base branch: assignments move between turns, and duplicate work surfaces only at the PR. Starting a step, leave a one-line claim in the notes folder (step, branch, worktree); a claim found there means ask, not race. This holds when the user hands you the step directly too: work your earlier report listed is what the orchestrator delegates next, so claim it before the first edit.

**A sibling you cannot see races you too.** Before creating something meant to exist once per target on shared state (an experiment on a flag, a ticket, a scheduled reminder), list what exists for it; after the write, read it back and count. Two means another session did the same: stop and ask which to keep. This covers a fix as well as a creation: before diagnosing a reported failure (a flaky test, an error, a bug), search the tracker and the open PRs by the failing file or test name. Someone often owns it already, and the search costs one call against a whole investigation. When delegating such a failure, run the search first and put its result in the brief.

**Tickets that meet in one file start in order, not at once.** Before fanning out, name the files each ticket will edit. Tickets that share a file keep one session each, but the second starts when the first has its PR open, stacked on it when it depends on it. Only tickets with disjoint files run in parallel: parallel writers on one file cost a rebase per merge, and adjacent insertions collide without a line conflict.

**Sibling PRs that each pass CI can still break the base together.** A clean `git merge-tree` proves only that no lines conflict: one PR renaming an export, test helper or URL shape while another adds a use of the old form merges cleanly and fails the build. Unless the base requires up-to-date branches, nothing re-runs a PR's checks against its siblings. Before reporting "ready to merge" while another open PR from the same plan touches the same module, merge them together in a throwaway worktree and run typecheck and the touched tests; when one PR renames or removes something, grep the other branches for the old name.

## Node discipline

Topology mechanics (barriers, worktree isolation, output schemas, the verify and loop-until-dry patterns) live in the Workflow tool description; restating them here drifts. Only what it omits belongs below:

- **Every node gets a contract** — bounded input passed explicitly, never assumed from a shared window; a node inferring its scope from ambient context silently changes behavior when the caller changes.
- **Constrain nodes that read secrets or permissions** — a node auditing credential/permission config must reason *statically* from the file text. Never prompt it to probe real secret paths (`.vault-token`, `*.pem`, `~/.ssh`) or test whether a deny could be bypassed: that trips the credential-exploration security monitor even for a benign audit, and taints the run's output.
- **A constraint belongs on EVERY node that touches the finding** — finder, verifier, adjudicator, synthesiser. A verifier handed permission findings probes them to "check" one, with the same result, so a static-only clause on the finder alone buys nothing. Write it once as a shared preamble string interpolated into every prompt, so no node can be added without it.
- **An audit node never runs the operation it audits** — a node reviewing a git gate reasons from the gate's source and test suite; it never fires `git commit` / `git push` / `rm` / `gh pr merge` to see what happens, throwaway repo or not. That is how a review run publishes a branch or deletes files, and the suite already encodes the outcomes.
- **A delegate inherits your traps only if you write them down** — pass every failure mode and standing decision already hit in that system, quoted in the brief: a file you point it at is not written down, since a line buried in a long file goes unread. Warned about one trap and not a second, it checks the first and reports confidently through the second as verified. Where its output reaches the user directly (a scheduled run, a notification, a posted summary), it also corroborates every figure against a reference of known scale and names it: with no round trip, the checks must be in the prompt.
- **A delegate that failed or stalled has usually already changed the tree.** A timeout, kill or error is not a rollback: its edits are applied, its verification is what did not happen — *unverified work that looks finished*, nothing marking the half-done files. "The other agents succeeded" never makes a branch complete. For every delegate without a clean report, run its verification yourself and say which files you covered that way. Where several agents share a branch, re-run the whole gate afterwards: partial edits conflict only once both are in the tree.
- **Return the failed unit, not the batch.** Send back only the failing unit with its verdict, the failing check, the evidence (`file:line`, expected vs observed) and a scope line ("fix this unit only"). Re-running units that passed rewrites correct work and makes each uncertain again.
- **A delegate must never adjust an assertion to match its own output.** That is its cheapest move: the test passes, it reports success in good faith, and the regression is pinned as correct. Say in the prompt that a check failing after its change is a finding to report, not a value to update, and that test expectations are out of scope unless you asked. A report that mentions changing an assertion is unreviewed: read the old and new expectation and decide which describes the behaviour you want; a plausible justification is what this mistake comes wrapped in.
- **Separate a delegate's measurements from its interpretations** — the counts and log lines it read are usually sound; the causal story around them often is not (it saw one slice and had every incentive to explain it). Verify the mechanism before repeating a causal claim in your own voice, above all somewhere durable: a PR description, a ticket, a closure note, a team message. "X is 404ing, so Y is broken" can be an accurate count welded to an invented cause.
- **Tier by judgment, on two dials** — `model` sets the capability floor, `effort` how hard the node works at it. Mechanical nodes (extract, classify, reformat) get a cheap model *and* low effort; the synthesis/adjudication node gets the strong model at high or above. Pull the model dial first: a frontier model at low effort where `haiku` would pass leaves most of the bill in place. Phase routing (below) decides which model is "the strong one".

## Model and effort routing

**Plan on Fable 5.2, code on Opus 5.5; nested sessions use the tiers above.** Planning is understand / spec / grill / design / review-the-approach; coding is implement / fix / verify. The boundary is the moment a plan is agreed, not the first file edit.

- **Subagents** — pass `model` on the Agent call, nested sessions included: `'fable'` for planning delegates (`Plan`, `product-manager`, spec and architecture review), `'opus'` for delegates that write code. Definitions in `agents/` carry no `model:` frontmatter: routing is per-call, since one specialist plans in one turn and implements in the next.
- **Workflow nodes** — same split via `opts.model`; cheap extract/classify nodes go to `haiku` in any phase.
- **Main session** — only the user's `/model` changes the session model (`settings.json` is write-blocked and would not apply mid-session). Outside an orchestrator, which never implements, state the switch once where the user is already answering (plan approval, spec sign-off): "Plan's agreed — `/model` to Opus 5.5 before I build."

The subagent/node `model` enum is `fable | opus | sonnet | haiku`: a tier, not a context variant. A 1M-context variant is a `/model` choice; through `start_session` it is untested.

**Per call, effort is a narrower surface than model.** `opts.effort` (`low | medium | high | xhigh | max`) exists on Workflow nodes; omit it to inherit the session effort. The **Agent tool takes `effort` too** (seen in its schema on 2.1.322, not exercised), but its description reserves it for an explicit ask by the user or these instructions, so a subagent that should be cheap gets a cheaper `model` first. A subagent or skill *definition* can pin `effort:` in frontmatter, fixing it for every call, so `agents/` definitions leave it out. Session effort is the user's to set, like session model.

## Saved workflows

A good run can be saved for reuse and watched live with `/workflows`. Built-in workflows and scripts in `.claude/workflows/` or `~/.claude/workflows/` resolve by name (`/<name>`); `scriptPath` launches any script by path. A repo-scoped workflow lives in that repo's `.claude/workflows/`. Running a saved workflow still requires opt-in. Worked example: `.claude/workflows/config-consistency-audit.js` (fan out over subsystems → verify each finding → synthesize a ranked report).

Don't document a launch or discovery mechanism as working until you've run it once: name resolution, flags and auto-discovery vary by harness version, and a failed launch describes that version only. State the verified behavior, not the plausible one.
