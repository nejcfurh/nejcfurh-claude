---
name: log-papercut
description: Record friction you hit in a tool, hook, skill or rule so it gets fixed — a flag the help lists that the tool rejects, a command that exits 0 on an error, an empty result that should match, a gate that blocks a harmless command, a skill step that is wrong — and tasks the model failed against a defined check, so they get re-run on the next model. Use it yourself, without being asked, then carry on with the task.
---

File one papercut per distinct problem, as soon as you have worked around it (or given up). Do not file the user's own mistakes, a task that is merely hard, or a failure you caused and fixed in the same step. A task you gave up on after it failed a defined check is a capability report (§1b), not "merely hard".

## 1. Check it is a papercut

It qualifies when the tooling, not the task, cost you turns:

- A tool's documented flag or argument is rejected, or behaves differently from its help.
- A command reports success (exit 0, "done") when it failed, or returns nothing where a match was certain.
- A hook or gate blocks a command that was harmless — a false positive. Name the gate.
- A skill or rule tells you to do something that is wrong, impossible, or out of date here.
- You needed more than about three attempts to get past the same error.

## 1b. Or a capability report

The model, not the tooling, could not finish the task: it had a defined check (a test, a command, an acceptance criterion), tried, and the check still failed when you stopped. Log it so `/retro usage` can re-run it when the model changes. Fill the five fields this way:

- component: `model:<model id>`, e.g. `model:claude-opus-5-5`.
- tried: the task and the prompt's shape, with the context it had.
- expected: the check that defined done.
- happened: what the check reported at the last attempt.
- fix: a better input, a better check, or `next model`.

Record the attempt and the check, never a verdict ("cannot do X"): a capability report is a test to re-run, not a fact (CLAUDE.md, *Never write an impossibility into memory*).

## 2. Log it

Run the logger with the sandbox off (`dangerouslyDisableSandbox: true`), because the sandbox denies writes to `~/.claude/state`. Make it a command of its own, so nothing else runs outside the sandbox. Pass exactly five arguments, each one plain sentence:

```bash
bash "$HOME/.claude/scripts/log-papercut.sh" \
  "<component: tool, hook, skill or rule name>" \
  "<what you tried, the exact command shape>" \
  "<what you expected>" \
  "<what happened, the key error text>" \
  "<what would fix it, or 'unknown'>"
```

Never put secrets, tokens, file contents, client or company names, or ticket identifiers in a field. Use the generic shape of a command, not its private arguments.

## 3. Confirm and continue

The script prints the line it wrote. Check it shows your five fields, mention the papercut to the user in one line, and continue the task.

| Failure | Fix |
| --- | --- |
| `usage:` error | You passed a number of arguments other than five. Quote each field. |
| `every field needs text` | A field was empty. Write `unknown` instead. |
| `not logged, cannot write` | The command ran in the sandbox. Run the same command with the sandbox off. If that is refused, tell the user and continue the task. |
| `No such file` for the script | The config is not installed in `~/.claude`. Tell the user and skip logging. |
