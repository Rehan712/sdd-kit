---
name: sdd:plan
description: Spec-driven development phase 2. Read an existing spec.md and produce plan.md alongside it, pulling in the relevant stack overlays from ~/.sdd/templates/stack-overlays/ and consulting the matching tech-stack subagent(s). Use when the user types /sdd:plan, says "plan this", "how would we build this", or asks for an implementation plan for a spec that already exists.
argument-hint: "[NNN-slug]"
---

# /sdd:plan — Produce an implementation plan

Phase 2 of the SDD workflow. Reads an accepted `spec.md`, designs the
implementation, writes `plan.md` next to it.

**Umbrella spec?** (`repos:` in spec.md frontmatter, lives in `~/.sdd/specs/`)
Read `~/.sdd/templates/umbrella-guide.md` §Plan and follow it wherever it
overrides this file.

**Dispatched phase?** If `~/.sdd/scripts/model-policy.sh --project . dispatch plan` prints
a CLI other than the one you are running on, this phase is configured to run
there — offer `bash ~/.sdd/scripts/spec-dispatch.sh plan <spec-dir>` (headless
run on that CLI; output captured to notes/, artifacts verified on return;
umbrella specs dispatch too — the run is rooted at the hub with declared repos
as read-only context) and run locally only if the user declines. Prints
nothing → run here as normal.

**Autopilot?** Running under `/sdd:go`: apply the auto-mode contract in
`~/.sdd/skills/sdd-go/SKILL.md` — never ask the user (unknown →
`[NEEDS CLARIFICATION: …]` marker and the chain stops), auto-accept the
upstream artifact with a STATUS Decisions line instead of confirming, and
dispatch a mapped phase directly instead of offering it.

**Claude Code: the design runs in a phase agent.** A skill's stamped
`model:`/`effort:` hold only for the turn that loaded it — the model only when
the user typed `/sdd:plan` — so a reply, a background agent's notice, or a
plain-language "plan this" drops the phase to the session's own model. Here:
step 1, and from step 2 only what needs the user (a draft spec to accept,
`[NEEDS CLARIFICATION]` markers to resolve). Then steps 2–8 run as one
foreground Agent call (`run_in_background: false`), `subagent_type:
general-purpose`, `model` and `effort` the outputs of
`~/.sdd/scripts/model-policy.sh --project <project-root> get plan claude alias`
and `… get plan claude effort` (a lookup that prints nothing → omit that
param; umbrella spec → no `--project`: hub-rooted phases stay on the machine
policy, as `spec-dispatch.sh` keeps them). Prompt: the spec dir, the project
root, what the user said about the design, and "You are the plan phase agent.
Read `~/.sdd/skills/sdd-plan/SKILL.md` and run steps 2–8 here (dispatch is
settled). Never ask the user: an unknown is a `[NEEDS CLARIFICATION: …]`
marker, then stop. Launch the agents it calls yourself, in the foreground.
Return the plan path, the plan-review verdict, any spec edit, and any stop
with its reason." Its reply
is a pointer: read STATUS.md and plan.md, then step 9 — or put a stop's
question to the user; once it is answered, resolve it as step 2 does (remove
the marker, log the answer in STATUS Decisions), then launch the phase agent
again — it resumes from STATUS.md and the artifacts. You are the phase agent,
or have no Agent tool → run the steps yourself; so does a machine with no
`~/.sdd/models.yml`.

## Step-by-step

### 1. Locate the active spec

Named slug/NNN → `<project>/.specify/specs/NNN-*/spec.md`, else the hub's
`~/.sdd/specs/NNN-*/`. Otherwise the most recently modified spec dir in the
resolved project (`ls -t <project>/.specify/specs/ | head -1`) — but skip
specs whose STATUS shows `phase: shipped|abandoned`, and confirm with the user
on any ambiguity. Project root via `~/.sdd/scripts/project-detect.sh`.

### 2. Read the inputs

- `STATUS.md` first — phase, settled decisions (don't relitigate), open questions.
- `spec.md`. If its status is still `draft`, confirm with the user the spec is
  final, then `~/.sdd/scripts/spec-status.sh --file spec.md set <dir> status accepted`.
  Any `[NEEDS CLARIFICATION: …]` markers: resolve with the user before
  designing; remove each as answered and log it in STATUS Decisions.
- `~/.sdd/constitution.md` + `<project>/.specify/constitution.md` (if present).
- Stack tags: `<project>/.specify/stack.yml`, else the project's registry
  entry. Load `~/.sdd/templates/stack-overlays/<tag>.md` for each.
- **Official skills** — `~/.sdd/templates/official-skills.md`. For each stack
  tag and domain the spec touches (Next.js, AWS, Stripe, UI/UX), load the
  skill the table names when the session lists it — only those — before
  consulting the experts. What a skill settles is written into plan.md as a
  decision, so implementers transcribe it instead of re-deriving it. A
  feature with UI: run `ui-ux-pro-max`'s design-system step once, persist it
  (`design-system/<project>/MASTER.md`), and name that file in plan §6.
- **Project routing** — `bash ~/.sdd/scripts/project-routing.sh match <project> plan`
  prints the planning skills and agents this project's own
  `.specify/routing.md` names, each with its signal (nothing for most
  projects; non-zero → a broken table: stop and report). Load the skills, and
  consult the agents in step 3, whose signal covers what the spec touches. On
  the project's conventions they outrank the official skills and overlays;
  what they settle is a plan.md decision too. `stack-routing.md` §Project
  routing has the rules.
- **Lessons from shipped specs** — `grep -m1 -H '^\*\*Cue:\*\*' ~/.sdd/knowledge/*.md`
  prints one cue per file. Open the files whose cue matches this spec, only
  those, and write what they settle into plan.md as a decision or an FM/INV row.
- `~/.sdd/briefs/<repo>.md` when it exists. Freshness first:
  `~/.sdd/scripts/brief-status.sh repo <repo>` — on `stale`/`unknown`, warn
  and suggest `/sdd:onboard --refresh <repo>`; never auto-refresh from here.
  A brief is a starting map — grounding rules still require re-verifying paths.

### 3. Consult stack expert(s)

**Project model overrides** — once:
`~/.sdd/scripts/model-policy.sh --project <project-root> overrides`. Each
line is a role this project remaps (`role  tier  alias  effort`): pass that
alias and effort as `model`/`effort` on every spawn of the role's agent in
steps 3, 4 and 7 (`stack-expert` = any `*-expert`, `explore` = `sdd-scout`,
`opponent` by name; `-` → omit that param). Prints nothing → nothing to pass.

Pick matching experts per stack tag from **`~/.sdd/templates/stack-routing.md`**
(§Planning consultation). Consult them **in parallel** via the Agent tool when
the spec touches unfamiliar, high-risk, or multi-stack surfaces where their
judgment adds value beyond the overlay and official skill. For straightforward
single-stack designs already covered by the overlay and official skill, read the
overlay and expert persona's refusals directly to avoid cold-start duplicate
reads.

### 4. Explore the codebase

Explore what the design depends on: existing patterns to reuse, code this change
must modify, contracts it must respect, and the exact test/lint/build commands.
Use `sdd-scout` (Agent tool, pinned to `explore`; fallback: `Explore`, no `model`
param unless the project overrides `explore`) in parallel for broad/unfamiliar
sweeps, multi-repo searches, or large docs lookups whose raw output would bloat
your context. For targeted files you already know you need to read in full, read
them directly instead of paying for a scout plus a re-read.

**Scouts locate; you verify.** Whenever a scout reports a file path, hook point,
or "no change needed" claim, re-read that code first-hand before it enters
`plan.md`.

### 5. Draft the plan

Fill `plan.md` from the template — every section, or an explicit "n/a":

1. **Approach** — one paragraph, referencing REQ-###.
2. **Architecture** — components, file paths, what changes where, and a
   **pattern anchor** per component: the existing file the implementer should
   mimic (every NEW file names one, or says explicitly "no precedent").
3. **Data model** — schemas, migrations.
4. **API / contracts** — new/changed endpoints, event payloads, **and the
   internal seams**: pre-decided signatures/types/constants at every task
   boundary, so two implementer sessions never negotiate a function shape.
5. **Dependencies** — packages, AWS resources, IAM.
6. **Stack overlay notes** — per-tag callouts from overlays + experts.
7. **Risks, failure modes and verification** — ranked likelihood × impact,
   concrete FM/INV rows, exclusions and typed test families as described below.
8. **Rollout** — flags, deploy order, observability, how each MET-### gets measured.
9. **Out of scope** — what came up but won't ship here.
10. **References** — ADRs, code paths, links.

Name the files, the IAM actions, the metric names. Vague plans produce vague code.

**Define proof before task numbers.** Read the shared
[`verification contract`](../../templates/verification-contract.md); it owns the
FM/INV table, verification-kind and locator grammar. Define stable FM-### rows
for concrete triggering inputs/sequences and their decided behavior. Turn
always/never promises into INV-### rows naming their scope and every enforcement
site. Share rows across affected components, register typed test families with
intended concrete locators, and record inapplicable component/category pairs
with reasons. Apply the project's stack defaults or explain their exclusion.
Planning needs no future task IDs or existing future test files; task
decomposition binds these families to owning tasks later.

Decide which behavioral tests each implementation component adds or extends
alongside its behavior. Reserve the Tests stage for integration spanning tasks
or stacks; a later integration owner cannot replace local behavioral proof.
Bindings locate tests; independent review still judges their assertions and
attacks covered and omitted scenarios. Choose the project's actual full-suite
and mandatory static `gate_checks` separately from optional stage checkpoints;
checkpoint stage membership waits for real task decomposition.

Run `bash ~/.sdd/scripts/sdd-analyze.sh <spec-dir> --phase plan` before handoff.
Fix errors and authoring warnings in a new plan; do not invent task numbers to
satisfy task-phase checks. Existing legacy warnings remain advisory.

**Write for the implementation tier.** The tasks this plan spawns may be
executed by a cheaper model than you (models.yml `implement:` role). Pre-make
every decision a mid-tier implementer would fumble — names, signatures, edge
cases, the anchor file to copy — and spend no words on what any model already
knows. Calibrate against the golden example:
`~/.sdd/templates/examples/001-api-key-expiry/plan.md` is the bar for anchor
and seam specificity.

### 6. Reconcile with the spec

If planning revealed the spec is wrong or ambiguous, **stop and fix the spec
first**; tell the user what changed and why. Then resume.

### 7. Plan review — one round

A wrong approach or a missing failure mode found now costs a plan edit; found
at the pre-ship opponent gate it costs a re-implementation. So the plan gets
one adversarial read before it leaves this phase — one round, never a loop.

1. Invoke the `opponent` agent (Agent tool, `subagent_type: opponent`; Codex:
   the `sdd-opponent` subagent; no subagents: adopt
   `~/.sdd/agents/opponent.agent.md` as a distinct pass). The dossier is paths
   only: `MODE: plan-review`, the spec dir, the project root, both
   constitutions.
2. Save its report verbatim to `<spec-dir>/notes/plan-review.md`.
3. Act on the verdict (`set` below is
   `~/.sdd/scripts/spec-status.sh set <spec-dir> plan_review <VALUE>`):
   - **SOUND** — fold every finding into the plan now: a failure mode becomes
     an FM/INV row (§7), a seam gets pinned (§4), a code mismatch is fixed
     after you re-read that code, a guess becomes a spec fix (step 6) or a
     `[NEEDS CLARIFICATION]`. A finding you reject gets one STATUS Decisions
     line with the reason. Re-run `sdd-analyze.sh <spec-dir> --phase plan`,
     then `set … SOUND`. Never re-invoke the reviewer to confirm your edits.
   - **UNSOUND** — `set … UNSOUND`, show the user the approach-level finding,
     stop. A reworked plan is a new plan and gets its own single round.
   - **BLOCKED** — `set … BLOCKED`, name the missing piece, stop.
4. Only the user can skip the review: `set … WAIVED` plus a STATUS Decisions
   line quoting them.

`/sdd:tasks` and `sdd-analyze.sh` refuse a plan whose `plan_review` is not
SOUND or WAIVED.

### 8. Update STATUS.md

`phase: plan`, `active_tool: claude`, bump `updated:` (spec-status.sh does the
bump). Append load-bearing architectural calls to the Decisions log with
one-line rationale; refresh Open questions; set Where-things-stand / Next
action → `/sdd:tasks`.

### 9. Hand off

Path to `plan.md`; the plan-review verdict and how many findings were folded
in; 3 bullets (approach, biggest risk, deploy strategy); next:
`/sdd:tasks`.

## Grounding

1. Never write a path, ID, or verdict from memory — only from a file read or command run this session.
2. Re-read the exact artifact lines before acting on them.
3. Unknown → ask or write `[NEEDS CLARIFICATION: <question>]`; never guess silently.
4. Paste real command output, never "it worked".
5. Artifacts disagree → stop, reconcile (spec > plan > tasks), say what changed.

## Rules

- **No code in this phase.** Plan only.
- **Reference REQ-### / AC-### everywhere** — every architectural choice traces to a requirement.
- **Honor the constitution**; surface any conflict explicitly.
- **Don't expand scope** — tempting refactors go to "Out of scope".

## Done when

- `plan.md` exists with all template sections completed (or "n/a").
- STATUS `plan_review` is SOUND or WAIVED — or the phase stopped on UNSOUND /
  BLOCKED and the user has the finding.
- The user has the path, the summary, and the next step.
- Any spec edits made during planning are saved.
