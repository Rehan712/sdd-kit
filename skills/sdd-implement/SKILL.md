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
[--task T### | --all]` (it pre-cuts the worktree, runs that CLI headlessly
inside it, and verifies with `sdd-analyze.sh` + `spec-evidence.sh` on return).
Umbrella: one repo slice at a time — add `--repo <name>` (the run executes
only that repo's `[repo:]` tasks; gate and Ship tasks stay here). The
orchestrated cross-repo `--all` never dispatches — it always runs here.
Single-repo `--all` on another CLI: prefer the loop,
`bash ~/.sdd/scripts/spec-loop.sh <spec-dir>` — one fresh headless session
per task in graph order (gates included), so no session carries the tasks
before it. It stops at the first Ship task, on two sessions without progress
(exit 1), or at its iteration cap (exit 8); re-running it resumes.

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
3. **Switch your working root to `$WT`.** All code edits, checkbox flips, and
   STATUS updates happen under `$WT/…`; the live spec dir is
   `$WT/.specify/specs/NNN-slug`. **Worktree guard, before the first edit of
   every session:** `git -C "$WT" rev-parse --abbrev-ref HEAD` must print
   `spec/NNN-slug` — anything else: stop, re-run spec-worktree.sh, don't edit.
   An edit on the wrong checkout is this workflow's most expensive mistake.
   Also check `git -C "$WT" status`: uncommitted changes mean an interrupted
   run — reconcile them against tasks.md (a `[~]` task owns them; finish it
   from what's there) before starting anything new.
4. **Consistency check:** `bash ~/.sdd/scripts/sdd-analyze.sh $WT/.specify/specs/NNN-slug`.
   Errors = broken artifacts; fix them first. Warnings are advisory.
   *Legacy specs* missing the Reality Check stage: copy it from
   `~/.sdd/templates/tasks-template.md`, resolve Gate 2's `Agent:` per the
   `/sdd:tasks` rules, re-run the check.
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

**Who edits — one answer per session:**

- **You have the Agent tool (Claude Code): the routed expert edits, you do
  not.** Dispatch it (`subagent_type` = the expert's name) with `$WT` and the
  worktree guard, the brief file's path to read first, the overlay path, and
  the return contract of §5. Its persona already carries the rules of §4 —
  don't repeat them, and don't read the constitutions or overlays yourself:
  the expert reads what it needs. A project-local agent has no kit persona —
  put §4's rules in its prompt.
- **No Agent tool (a single-agent CLI, or the spawn depth is used up): you
  are the implementer.** Read the brief file, the expert's persona file
  (`~/.sdd/agents/<expert>.md`), the overlay and any constitution rule that
  bites, then follow §4 yourself.

After steps 4–5 on a task matching a security trigger, run `security-reviewer`
over the task's diff (`Scope: task` — its checklist; the built-in branch-wide
review runs once, in §5a): CRITICAL/HIGH findings block — open `T###s<n>`
follow-ups under the same stage and stop; MEDIUM/LOW get follow-ups or a
note, no block.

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

**Recon goes to the scout.** What the brief does not already answer — every
caller of a function about to change, the existing helper to reuse, a
library's API, the exact test command — is one narrow question per
`sdd-scout` (Agent tool; the kit's read-only scout on the `explore` role's
tier; not registered → `subagent_type: Explore`), sent in parallel in one
message. Scouts locate; the implementer verifies: re-read what a report cites
before it shapes an edit. A lookup one command answers is not worth a spawn.

### 5. Verify acceptance — run it, don't claim it

Follow the deterministic protocol below: workers capture exact task Verify with
`--from-task --no-tick --summary --return`, which prints the structured return;
the invoker saves it as printed and accepts it.
A failed acceptance gets one escalation retry, then stops dispatch.
Before that retry, don't read the failing log yourself: send one `sdd-scout`
(log-digest mode; not registered → `subagent_type: Explore`) the failed capture’s
`diagnostics.txt` (or `output.log` when full retention is enabled), and put its digest —
first failure, file:line, error signature — in the retry brief.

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

Use spec-gate accept as described below for automated and declared manual
proof; it is the only path that ticks an implementation task, and it writes the
*Evidence:* line itself. Gate and Ship administration tasks — the ones with no
*Verify kind:*/*Tests:* family, whose artifact is a gate report or a PR —
retain the legacy bookkeeping path,
`bash ~/.sdd/scripts/spec-task.sh done <spec-dir> T### --evidence "<observed>"`.
Refresh STATUS after acceptance. Mark tasks.md complete only when all tasks are [x].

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

## Grounding rules — non-negotiable

1. Never write a path, ID, or verdict from memory — only from a file read or command run this session.
2. Re-read the task's *Files:*/*Acceptance:*/*Refs:* and the AC text before implementing — satisfy exactly that.
3. Unknown → ask or surface; a silent guess is the failure mode this workflow exists to prevent.
4. Evidence is a captured run (`spec-run.sh`), never a typed "tests pass".
5. Artifacts disagree → stop; spec wins; fix downstream, tell the user, then implement.

## Rules

- One task per pass by default. Work only in `$WT` after pre-flight.
- Only spec-gate accept ticks new-contract implementation tasks after validated proof.
- Never run a gate yourself; never expand a task's scope.
- Honor constitutions and overlays; keep STATUS current and short.
- **Hotfix escape hatch:** a genuine production emergency may bypass SDD —
  fix on a hotfix branch, then backfill: a one-page spec of what changed, a
  retro entry, and follow-up tasks for anything dirty. The bypass is logged,
  never silent.
- **Requirements changed mid-implement?** That's a spec revision: stop,
  update spec.md via `/sdd:specify` against the existing dir (new REQ/AC ids
  APPEND — never renumber shipped ones), let `/sdd:tasks` extend tasks.md,
  and note in STATUS Decisions whether passed gate verdicts are stale.

## Done when

- The task's box is `[x]` with its *Evidence:* line (written by the accepting
  script, not by hand), code matches its *Files:*, acceptance verified through
  deterministic acceptance (or the impossibility reported), a commit message proposed, and the user has the
  next action.

## Deterministic implementation and gate protocol

Use the worktree-local scripts when changing the kit itself; otherwise use the
installed scripts. Let S be that scripts directory, SPEC the live spec path.
Check the spec's resolved policy once at start with
`bash "$S/spec-gate.sh" mode "$SPEC"` (`mode=fast | off | strict`):

- **`mode=fast` (default for new specs):** Single-task direct runs use
  `bash "$S/spec-run.sh" "$SPEC" T### --from-task --summary` (zero snapshots,
  bounded summary, mutex-locked tick). Dispatched workers use
  `--from-task --no-tick --summary --return` (emits a lightweight
  `Verification-Return: fast` receipt) + `spec-gate.sh accept` (~20ms, verifies
  the real run and ticks under lock with zero parallel `[P]` races). Skip
  `spec-gate.sh checkpoint` when `checkpoints=off`; when `checkpoints=configured`,
  it runs only the stage's configured commands. Before each gate, run
  `bash "$S/spec-gate.sh" round "$SPEC" "$GATE" --ensure-floor` (single call:
  Git-fingerprinted, cached on unchanged trees, skips re-running historical
  tasks, defers full `gate_checks` on Opponent Round 2+ under `first-and-rc`,
  emits compact `FLOOR-*/summary.txt`, and reserves the round); pass
  `summary.txt` to the gate, then persist the report with `round --complete`.
- **`mode=off`:** Run `bash "$S/spec-run.sh" "$SPEC" T### --from-task --summary`
  (or worker `--return` + `accept`). Skip `checkpoint` and `floor`; still run
  `spec-gate.sh round` / `round --complete` when `round_cap` is non-zero.
- **`mode=strict` (`verification_contract: 1`):** Follow steps 1–7 below in full.

Read the task verbatim and provide an authoritative brief: exact source revision,
decided anchors/seams, REQ/AC text, required FM/INV tests, Verify and acceptance —
`bash "$S/spec-brief.sh" "$SPEC" T###` copies exactly that from the artifacts
into a file; hand over its path instead of retyping it.
Planning consultation may propose decisions; implementation requests only a
missing slice unless a new decision is required.

1. Finish all source edits in a batch before any acceptance capture. Workers
   never tick tasks. Wait for every editing worker at this batch barrier; no
   new editing batch, commit or source mutation until captures and acceptance
   finish. Refresh historical [x] proof when stale; never reopen implementation
   solely because proof aged.
2. Run `bash "$S/spec-run.sh" "$SPEC" T### --from-task --no-tick --summary --return`.
   A passing capture prints the complete Verification-Return block — authentic
   capture ID, canonical summary and every required FM/INV-to-test mapping:
   the worker returns it exactly as printed, never typed. Manual tasks use the
   declared artifact observation grammar of the shared
   [verification contract](../../templates/verification-contract.md), never a fabricated
   command exit or bare evidence text.
3. The invoker runs `bash "$S/spec-gate.sh" accept "$SPEC" T### "$R"`, with
   `R="$SPEC/notes/verification/returns/T###.txt"`: a return is spec
   bookkeeping, and a stray return.txt in the worktree changes the input
   manifest, so acceptance rejects the fresh capture as stale.
   Only its exit 0 accepts the task. Missing, forged, failed or stale returns
   leave tasks unchanged. On failure allow one escalation retry with the gap
   named and the existing implement-hard policy; a second failure stops
   dispatch. Intentional negative controls are recorded separately from retries.
   Pass the bounded receipt summary and failure diagnostics. Full logs are available when capture retention is enabled.
4. After acceptance/commits at each exact authored stage boundary run
   `bash "$S/spec-gate.sh" checkpoint "$SPEC" "$STAGE"`. Nonzero stops
   next-stage dispatch, including when no stage commands exist but retained
   completed-task coverage fails.
5. Before EACH independent gate invocation run
   `bash "$S/spec-gate.sh" floor "$SPEC"`, then
   `bash "$S/spec-gate.sh" round "$SPEC" "$GATE"`.
   Nonzero from either stops gate dispatch; exit 4 is the round-cap refusal,
   never a report to reinterpret. Pass the granted round, source and floor,
   full spec/task paths, source manifests, prior reports, and staged/dirty/
   untracked diff to the gate. Valid execution can be shared; semantic verdicts
   remain independent. Opponent precedes reality-check; both keep their defaults.
6. Persist the returned report only through
   `bash "$S/spec-gate.sh" round "$SPEC" "$GATE" --complete "$P"`, with
   `P="$SPEC/notes/verification/reports/$GATE.md"` — a report left beside the
   code changes the manifest that the next capture and floor verify. Save
   exactly the report: `## Round` through its `gate-round-end` marker. Text
   the reviewer put before or after it is not the report, and anything after
   the marker fails completion.
   Reconcile interrupted reservations explicitly with --reconcile; never reset
   history or infer a review completed. Rounds 1–3 are permitted for EACH gate.
   Round 4+ needs exact-gate/exact-next-round user waiver or accepted spec
   revision, UTC ordered after the prior report, in STATUS Decisions. Autopilot
   cannot authorize itself. A waiver authorizes one invocation, never clearance.
   Validate the entry when it is written with
   `bash "$S/spec-gate.sh" waiver "$SPEC" "$GATE" <round>`: same grammar and
   the same diagnostics as the reservation, reserving nothing and changing no
   state. A waiver that has never been parsed is not an authorization.
7. For CHALLENGED/NEEDS WORK, create follow-ups by stable defect Class with all
   known sites and a sibling sweep/test in the same fix; retain every established
   blocker. Re-review changed, affected and previously unexamined surfaces,
   including unchanged code with a concretely triggered defect. Never narrow
   severity or scope to hit a round/cost target. Keep security-reviewer authority,
   configured models and separate gate roles unchanged.
