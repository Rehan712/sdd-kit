---
name: sdd:implement
description: Spec-driven development phase 4. Execute tasks from tasks.md — one task (or a named T###) per pass by default, orchestrated for --all. Makes the code changes in the spec worktree, runs the acceptance check, ticks the checkbox with evidence, and proposes a conventional commit. Use when the user types /sdd:implement, /sdd:implement T###, or says "start implementing the spec", "do the next task", or similar.
argument-hint: "[T### | --all] [NNN-slug]"
---

# /sdd:implement — Execute the tasks

Phase 4 of the SDD workflow. Reads `tasks.md`, executes the next pending task
(or a named one), and marks it done — evidence and checkbox as one edit.

**Umbrella spec?** If `spec.md` has `repos:` frontmatter, read
`~/.sdd/templates/umbrella-guide.md` §Implement and follow it wherever it
overrides this file. Everything below assumes single-repo.

**Dispatched phase?** If `~/.sdd/scripts/model-policy.sh --project . dispatch implement`
prints a CLI other than the one you are running on, offer the dispatch and
run locally only if the user declines; prints nothing → run here as normal.
Single-repo: `bash ~/.sdd/scripts/spec-dispatch.sh implement <spec-dir>
[--task T### | --stage <st> | --all] [--time-budget N]` (it pre-cuts the worktree, runs that CLI headlessly
inside it, and verifies with `sdd-analyze.sh` + `spec-evidence.sh` on return).
Umbrella: one repo slice at a time — add `--repo <name>` (the run executes
only that repo's `[repo:]` tasks; gate and Ship tasks stay here). The
orchestrated cross-repo `--all` never dispatches — it always runs here.
Single-repo `--all` on another CLI: prefer the loop,
`bash ~/.sdd/scripts/spec-loop.sh <spec-dir> [--granularity task|stage] [--time-budget N]` —
one headless session per task (`task`, default) or per pure-task stage (`stage`,
keeping gates isolated). It stops at the first Ship task, on two sessions without
progress (exit 1), at its iteration cap (exit 8), or on time budget (exit 9); re-running resumes.

**Autopilot?** Running under `/sdd:go`: apply the auto-mode contract in
`~/.sdd/skills/sdd-go/SKILL.md` — always orchestrated mode (`--all`) with the
Open-PR stop-point, never ask the user (unknown → `[NEEDS CLARIFICATION: …]`
marker and the chain stops), and where the bounded gate loop says the user
authorization is required for round 4+, stop the chain instead — autopilot has no waiver
authority.

## Pre-flight (once per spec)

1. **Read `STATUS.md`** — phase, locked decisions, open questions, existing
   `branch:`/`worktree:`. If STATUS names a live worktree, operate there.
2. **Cut/reuse the worktree** (idempotent):
   `WT="$(~/.sdd/scripts/spec-worktree.sh <spec-dir> | tail -1)"` — branch
   `spec/NNN-slug` from the base branch (`--base` > stack.yml `base_branch:` > `dev`, else the repo's default branch),
   worktree at `<repo>.worktrees/NNN-slug`.
3. **Switch working root to `$WT`.** All code edits, checkbox flips, and
   STATUS updates happen under `$WT/…` (live spec dir: `$WT/.specify/specs/NNN-slug`).
   **Worktree guard before the first edit:** `git -C "$WT" rev-parse --abbrev-ref HEAD`
   must print `spec/NNN-slug` — anything else: stop and re-run `spec-worktree.sh`.
   Check `git -C "$WT" status`: uncommitted changes mean an interrupted run —
   reconcile them against tasks.md (a `[~]` task owns them) before starting anything new.
4. **Consistency check:** `bash ~/.sdd/scripts/sdd-analyze.sh $WT/.specify/specs/NNN-slug`.
   Fix errors first; warnings are advisory. *Legacy specs* missing the Reality Check
   stage: copy it from `~/.sdd/templates/tasks-template.md`, resolve Gate 2's `Agent:`
   per `/sdd:tasks`, and re-run.
5. **Update state** (`S=~/.sdd/scripts`): STATUS `phase: implement`,
   `active_tool: claude` (`$S/spec-status.sh set <dir> …`); first run only:
   `$S/spec-status.sh --file spec.md set <dir> status implementing`, same for
   plan.md, and `--file tasks.md … status in-progress`.

## Two execution modes

| User said… | Mode | Behavior |
|---|---|---|
| `/sdd:implement` · `/sdd:implement T###` · "next task" | **single-task** | You run steps 1–8 below for one task. |
| `--all` · "implement the spec" · "do all of them" | **orchestrated** | Hand `tasks.md` to the `sdd-orchestrator` agent via the Agent tool. Prompt contains: `$WT`, the live spec dir path, project root + stack tags, the user's stop-point, both constitution paths. It owns steps 3–8, batches `[P]` tasks, commits per task, runs the gates with script-enforced round reservations, and reports. Resuming an aborted `--all` run is just `--all` again — it skips `[x]`, reconciles `[~]` against the worktree. |

## Single-task flow

### 1–2. Pick the task; read its context

The named `T###`, else the first row of
`bash ~/.sdd/scripts/spec-graph.sh next "$WT/.specify/specs/NNN-slug"` (the
live spec dir — the base checkout's copy is never ticked) — the next task whose
dependencies are all `[x]`, computed rather than eyeballed (a non-zero exit is
a broken graph: fix tasks.md first). Skip `[x]`; a `[~]` task is yours
to finish from whatever the worktree already has. If the task is **blocked**
(waiting on `[EXTERNAL: …]`, a deploy, or user input), don't dead-end: note the
blocker in STATUS, skip to the next unblocked task, tell the user.

Read the task block (subject/files/acceptance/verify/refs) — enough to route
it and to judge the security triggers. Then write the implementer's context
with `bash ~/.sdd/scripts/spec-brief.sh <live spec dir> T###`: it copies the
task, the REQ/AC text and the plan sections and FM/INV rows its *Refs:* name
into `notes/verification/briefs/T###.md` and prints the path. **Pattern
anchors and internal seams are transcribed from that file, never re-decided.**

### 3. Route — and who edits

Gate task (under `## Reality Check` or carrying `Agent:`) → **§5a**. Ship task
→ **§5b**. Otherwise pick the stack expert per
**`~/.sdd/templates/stack-routing.md`** (the one shared table — includes
tie-breakers, Tests/Docs rows, and the cross-cutting security pass, whose
trigger list lives in `agents/security-reviewer.md`).

**Project routing first.**
`bash ~/.sdd/scripts/project-routing.sh match "$WT" implement --task <live spec dir> T###`
prints what the project's own table (`.specify/routing.md`) names for this
task's files — nothing for most projects; non-zero is a broken table: stop
and report it. An `agent` line is the writer, in place of the kit expert.
`skill` lines leave the writer as routed (`general-purpose` when no kit row
fits); the brief already lists them by path. Rules and models:
`stack-routing.md` §Project routing.

**Who edits — delegate when it pays:**

- **Delegate to the routed specialist (Agent tool)** when it adds value:
  parallel `[P]` batches, model-tier cost savings or `[hard]` escalation
  (`models.yml` maps the writer to a different model/effort than this session),
  project-local custom agents, or large multi-file tasks that benefit from
  isolated context. Pass `$WT` + worktree guard, the brief file's path, the
  overlay path, and the §5 return contract (kit personas already carry §4's
  rules; include them for project-local agents).
- **Edit directly** when you have no Agent tool, or on a small single-task edit
  where no project-local agent owns the files and no model-tier split applies —
  read the brief, overlay, and expert persona's refusals first, then follow §4.
  Skipping a cold subagent spawn avoids duplicate reads on small changes.
- **Gates and security stay isolated:** `opponent`, `reality-check`, and
  `security-reviewer` always run as fresh-context read-only subagents.

In single-task mode, after steps 4–5 on a task matching a security trigger in
`agents/security-reviewer.md`, run `security-reviewer` over the task's diff
(`Scope: task`): CRITICAL/HIGH findings block — open `T###s<n>` follow-ups
under the same stage and stop; MEDIUM/LOW get follow-ups or a note, no block.
(Orchestrated `--all` runs consolidate to the single branch-wide `Scope: branch`
pass in §5a unless a task changes a foundational trust boundary.)

**Model escalation.** When dispatching via the Agent tool and
`~/.sdd/models.yml` exists: for a task marked `[hard]`, for any re-dispatch
after a failed acceptance, and for gate follow-ups (`T###o*`/`T###a*`), pass
the output of
`~/.sdd/scripts/model-policy.sh --project "$WT" get implement-hard claude alias`
as the Agent tool's `model` param (it prints opus/sonnet/haiku/fable — a full
model id in the policy maps to its family) **and** the output of
`… get implement-hard claude effort` as its `effort` param. Both: the hard
tier is often the implementer's own model at a higher effort, and the model
alone would repeat the dispatch unchanged.
Escalate on retry — never repeat a failure at the tier that just produced it.
A lookup that prints nothing → omit that param; no policy → dispatch normally.

**Project model overrides.** Once per session,
`~/.sdd/scripts/model-policy.sh --project "$WT" overrides` lists the roles
this project remaps (`.specify/models.yml`): pass each line's alias and
effort on every spawn of that role's agent, as `stack-routing.md` §Project
routing → Models spells out. Prints nothing → nothing to pass. Escalation
above still wins.

### 4. Implement — the rules whoever edits follows

Edit exactly the files the task names. Smallest change that satisfies
acceptance + AC. No drive-by refactors; no error paths the plan didn't call
for. A genuinely required sibling change = a new task, not scope creep.

**The checks are not yours to loosen.** Existing tests, `gate_checks` in
`.specify/stack.yml`, and CI, lint and type configuration decide what passes.
Don't delete, skip or relax one unless the task or the plan asks for it. When
the task changes what one checks (an expected value, a snapshot, a project
reference), update it to match. If one looks wrong for any other reason, stop
and report it.

**Ponytail — the smallest *complete* change.** Reuse before writing: the
plan's pattern anchor and existing helpers first, then the standard library,
then an installed dependency. No abstraction, option, or dependency the task
did not ask for; a known limit gets a `shortcut: <limit>, <when to upgrade>`
comment. Ponytail's rules already in context (its plugin injects them at
session and subagent start) → follow those; otherwise load the
`ponytail:ponytail` skill before the first edit when the session lists it.
The task outranks it: never cut a
test the task binds, validation at a trust boundary, error handling that
prevents data loss, or a decision the plan already made.

**Official skills first.** A vendor-maintained skill the session lists
outranks the overlay and memory on that vendor's API: the overlay's
`## Official skills` section names it (Next.js bundled docs and workflow
skills, `aws-core`, `ui-ux-pro-max`), and any Stripe code loads
`stripe-best-practices`. Load only the one the task touches, before the first
edit — the table and precedence are `~/.sdd/templates/official-skills.md`.

**Style.** Project lint/format config and the file being edited win; lines
the task does not touch are never restyled. The style guide the stack overlay
names (`~/.sdd/templates/style-guides/` — the Google Rust and TypeScript
guides, digested) is read for a new file, or when the project has no linter
or formatter config for the language.

**Use `sdd-scout` when recon pays.** For broad sweeps, long docs, or large
failure logs that would bloat your context (or benefit from the cheaper
`explore` tier), send narrow parallel `sdd-scout` questions (fallback:
`Explore`) and re-read cited lines before editing. Do targeted reads directly.

### 5. Verify acceptance — run it, don't claim it

In default `mode=fast` (or `mode=off`), single-task direct runs use
`bash "$S/spec-run.sh" "$SPEC" T### --from-task --summary` (verifies and ticks
under lock). Dispatched workers and `mode=strict` runs capture with
`--from-task --no-tick --summary --return` and the invoker accepts via
`spec-gate.sh accept`. A failed acceptance gets one escalation retry, then
stops dispatch. Before retrying, pass compact `diagnostics.txt` (≤ 20 lines)
directly; use `sdd-scout` (log-digest mode; fallback: `Explore`) when the
failure log is long so raw output stays out of your context.

### 5a. Pre-ship gates (opponent, then reality-check)

Gate tasks are **never run by you** — delegate via the Agent tool. Opponent
(default CHALLENGED) first; reality-check (default NEEDS WORK) second.

0. **One branch-wide security pass, before opponent round 1.** When the
   spec's diff (`git -C $WT diff <base>...HEAD --stat`) matches any trigger
   in `agents/security-reviewer.md`, run one `security-reviewer` with
   `Scope: branch`, the worktree path and that diff command — the only pass
   that runs the built-in `security-review`. CRITICAL/HIGH → `T###s<n>`
   follow-ups (`###` = the opponent gate task) under Reality Check, and stop.
   Later rounds repeat it only when a follow-up touched a trigger.
   **Then the project's own reviewers, once.**
   `bash ~/.sdd/scripts/project-routing.sh match "$WT" review --diff <base>`
   — one read-only review per line it prints, BLOCKING findings →
   `T###p<n>` follow-ups under Reality Check, and stop until they pass
   (`stack-routing.md` §Project review). Prints nothing → go on.
1. **Resolve the persona file.** Opponent: the task's `Agent:` field
   (`~/.sdd/agents/opponent.agent.md`). Reality-check, in order: task `Agent:`
   field → project constitution's "Reality-check agent" pin → project-local
   `.claude/agents/reality-?check.*\.md` (ask if several) → hub default
   `~/.sdd/agents/reality-check.agent.md`.
2. **Assemble the dossier — paths, not pasted contents** (the gate reads files
   itself; don't burn the context twice): spec dir path (spec.md / plan.md /
   tasks.md / notes/opponent.md for reality-check), worktree path + the base
   and spec branch names (the opponent's `code-review` range is
   `<base>...spec/NNN-slug`) +
   the exact diff command (`git -C $WT diff <base>...HEAD`), project root,
   both constitution paths, the project's stack tags, and the persona's
   verdict instruction (opponent → "CLEARED / CHALLENGED / BLOCKED, default
   CHALLENGED"; reality-check → "READY / NEEDS WORK / FAILED, default NEEDS
   WORK").
3. **Invoke.** Hub personas are registered agent types — use
   `subagent_type: opponent` / `reality-check` (persona = system prompt, model
   policy pre-stamped). Project-local personas: `subagent_type: general-purpose`
   with the persona file's full contents leading the dossier; if
   `~/.sdd/models.yml` exists, pass the output of
   `~/.sdd/scripts/model-policy.sh --project "$WT" get reality-check claude alias` as the Agent
   tool's `model` param (prints nothing → omit it).
4. **Complete** through spec-gate round --complete after the floor and reservation
   required below. Record the validated verdict in STATUS.
5. **Outcome.** CLEARED → opponent task complete; READY → reality-check complete.
   Open `lean-*` minors on a CLEARED report are not follow-ups: list them in
   the hand-off and let the user decide — fixing one is a source change that
   re-opens the gates, never an automatic extra round.
   CHALLENGED / NEEDS WORK → class-wide follow-ups with sibling sweeps and tests,
   a fresh floor and another permitted reservation. BLOCKED / FAILED / empty
   response stops dispatch; never self-certify.

### 5b. Ship

**Open PR** task: confirm STATUS shows CLEARED + READY (spec-pr.sh enforces
this too — exit 4; `--force` works only with `--draft`). Run
`~/.sdd/scripts/spec-pr.sh <spec-dir>` from the worktree — it pushes, opens
the PR, and writes `pr:` + `phase: review` into STATUS itself. Tick the task.
From here the PR belongs to **`/sdd:review`** (CI triage, review feedback,
merge, teardown) — tell the user that's the next command.

**Roll out** task (after /sdd:review reports merged): follow its acceptance
(flags/deploy/dashboards, incl. ACs deferred as UNVERIFIABLE), then
`phase: shipped`. **Retro** task: run `/sdd:retro`; don't skip it — it's how
the next spec starts smarter.

### 6. Mark done — tick and evidence are ONE edit

For `mode=strict` and worker-dispatched tasks, `spec-gate accept` is
the only path that ticks an implementation task (writing `*Evidence:*`
atomically); in `mode=fast`/`off` single-task direct runs, `spec-run.sh --from-task --summary`
verifies and ticks directly. Gate and Ship administration tasks — with no
*Verify kind:*/*Tests:* family, whose artifact is a gate report or PR — use
`bash ~/.sdd/scripts/spec-task.sh done <spec-dir> T### --evidence "<observed>"`.
Refresh STATUS after acceptance; mark tasks.md complete when all tasks are `[x]`.

### 7. Propose a commit (don't run it)

```
<type>(<scope>): <subject>

Implements T### of spec NNN-<slug>.

Refs: REQ-###, AC-###
```

Wait for the user — they may bundle tasks. (Orchestrated mode commits per task.)
Headless run whose dispatcher note says nobody is waiting (`spec-loop.sh`):
there is no one to accept a proposal, and the next session must start from a
clean tree — commit the accepted task yourself on the spec branch (one task,
one commit, this message; never push).

### 8. Next

Bounded run ("next 3", "through T007") → loop. Default → stop after one,
summarize, offer the next. "Do all" → that's orchestrated mode, not a loop here.
A resume or handoff prompt you write names roles, never models — the next
session may be on another CLI: "follow the model policy", not "opus/high".

## Grounding

1. Cite paths, IDs, and verdicts only from files read or commands run this session.
2. Surface unknowns instead of guessing; evidence is a captured run (`spec-run.sh`), never a typed claim.
3. If artifacts disagree, stop — spec wins; fix downstream, tell the user, then implement.

## Rules

- One task per pass by default; work only in `$WT` after pre-flight; never run a gate yourself or expand scope.
- Honor constitutions and overlays; keep STATUS current and short.
- **Hotfix escape hatch:** a genuine production emergency may bypass SDD — fix on a hotfix branch, then backfill a one-page spec, retro entry, and follow-ups so the bypass is logged.
- **Mid-implement requirement change:** stop, update spec.md via `/sdd:specify` (append new REQ/AC ids, never renumber), let `/sdd:tasks` extend tasks.md, and note stale gate verdicts in STATUS Decisions.

## Done when

- Task is `[x]` with captured `*Evidence:*`, code matches `*Files:*`, commit message proposed, and next action stated.

## Deterministic implementation and gate protocol

Use worktree-local scripts when changing the kit itself; otherwise installed
scripts (`S` = scripts dir, `SPEC` = live spec path). Check policy once at start:
`bash "$S/spec-gate.sh" mode "$SPEC"` (`mode=fast | off | strict`):

- **`mode=fast` (default for new specs):** Single-task direct runs use
  `bash "$S/spec-run.sh" "$SPEC" T### --from-task --summary` (zero snapshots,
  bounded summary, locked tick). Dispatched workers use
  `--from-task --no-tick --summary --return` (`Verification-Return: fast`) +
  `spec-gate.sh accept`. Skip `checkpoint` when `checkpoints=off`. Before each
  gate, run `bash "$S/spec-gate.sh" round "$SPEC" "$GATE" --ensure-floor`
  (Git-fingerprinted, cached on unchanged trees, defers full `gate_checks` on
  Opponent R2+ under `first-and-rc`, writes compact `FLOOR-*/summary.txt`,
  reserves round); pass `summary.txt` to the gate and persist via `round --complete`.
- **`mode=off`:** Run `spec-run.sh "$SPEC" T### --from-task --summary` (or
  worker `--return` + `accept`), skip `checkpoint`/`floor`, still track rounds
  when `round_cap` is non-zero.
- **`mode=strict` (`verification_contract: 1`):** Follow steps 1–7 below:

Generate the brief via `bash "$S/spec-brief.sh" "$SPEC" T###` and pass its path.

1. Finish all source edits in a batch before capture/acceptance (batch barrier;
   workers never tick tasks). Refresh stale historical `[x]` proof without
   reopening implementation.
2. Run `bash "$S/spec-run.sh" "$SPEC" T### --from-task --no-tick --summary --return`
   and return the printed Verification-Return block verbatim. Manual tasks use
   the [verification contract](../../templates/verification-contract.md) observation grammar.
3. Invoker runs `bash "$S/spec-gate.sh" accept "$SPEC" T### "$R"` with
   `R="$SPEC/notes/verification/returns/T###.txt"` (keeping returns out of the
   worktree manifest). Only its exit 0 accepts the task. Allow one escalation
   retry on failure (`implement-hard`); a second failure stops dispatch.
4. At exact authored stage boundaries run `bash "$S/spec-gate.sh" checkpoint "$SPEC" "$STAGE"`.
5. Before each independent gate run `bash "$S/spec-gate.sh" floor "$SPEC"`, then
   `bash "$S/spec-gate.sh" round "$SPEC" "$GATE"` (exit 4 = round-cap refusal;
   stop). Opponent precedes reality-check; both keep their defaults.
6. Persist reports only via `bash "$S/spec-gate.sh" round "$SPEC" "$GATE" --complete "$P"`
   with `P="$SPEC/notes/verification/reports/$GATE.md"` (`## Round`
   through its `gate-round-end` marker; nothing after). Reconcile interrupted reservations
   with `--reconcile`. Rounds 1–3 are allowed per gate; round 4+ requires an
   exact-gate/next-round UTC-ordered user waiver in STATUS Decisions (validate
   with `bash "$S/spec-gate.sh" waiver "$SPEC" "$GATE" <round>`).
7. On CHALLENGED/NEEDS WORK, open class-wide follow-ups with sibling sweeps/tests;
   re-review changed, affected, and unexamined surfaces, including unchanged code
   with a triggered defect. Keep security-reviewer authority, models, and separate
   gate roles unchanged.
