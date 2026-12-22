---
name: sdd:audit
description: Audit the SDD kit or a project's instruction surface (CLAUDE.md, AGENTS.md, skills, agents, models.yml) for harness anti-patterns that hobble frontier models — boosters, reasoning scaffolds, verification rituals, standing delegation mandates, retired model fossils, and oversized skills — plus review recorded harness friction reports and dispatch telemetry. Use when the user types /sdd:audit, says "audit the harness", "unhobble the prompts", or after upgrading to a newer frontier model.
argument-hint: "[--kit | <project-path>]"
---

# /sdd:audit — Calibrate the harness for frontier models

Agent harnesses accumulate structure written to patch older model limitations. As models improve, yesterday's guardrails become today's cost and rigidity. This skill runs the deterministic audit first, then applies judgment to separate dated cruft from load-bearing context and controls.

## Step-by-step

### 1. Run the deterministic scanner

- Kit audit: `bash ~/.sdd/scripts/sdd-audit.sh --kit`
- Project audit: `bash ~/.sdd/scripts/sdd-audit.sh <project-path>` (defaults to cwd)
- The scanner only matches phrases it knows. On Claude Code, also load the bundled `claude-api` skill with `prompt-audit` (instruction text) and `harness-audit` (loops, limits, request settings) when the session lists it; the user can also type `/doctor prompt-audit <path>`.

Read its findings and empirical signals (`harness-reports.jsonl` and `telemetry.jsonl`). If specs exist with friction reports, inspect them with `bash ~/.sdd/scripts/spec-report.sh list <spec-dir>`.

### 2. Establish provenance and classify each finding

For each flagged line (and any non-greppable friction in `harness-reports.jsonl`):

1. **Check provenance** where git history is available (`git log -S` / `git blame`): which failure, on which model, did this line prevent — and does it still reproduce?
2. **Apply the deletion test:** *Could the current model already know or do this on its own?*
   - **Keep what only the author knows:** product context, environment facts, architecture invariants, tool contracts, and the *reasons* behind constraints.
   - **Keep load-bearing controls (never remove):** deterministic scripts (`sdd-analyze.sh`, `spec-gate.sh`, `spec-pr.sh`), structural boundaries (`scout-guard.sh`, worktree guard), security policy (`security-reviewer`), and final completion gates (`opponent`, `reality-check`).
   - **Propose removing or rewriting:** ALL-CAPS boosters without rationale (prefer `effort` in `models.yml`), reasoning scaffolds (`<scratchpad>`, `think step by step`), checkless verification rituals (`double-check your work`), standing delegation mandates on non-gate work (replace with when delegation pays vs working directly), retired model pins, and oversized skill bloat (>24 KB).
3. **Ask what no scanner can answer:**
   - If the model gets this rule wrong once, can it be undone? If not, a sentence is not enough: propose the script, hook, deny rule or CI check that enforces it.
   - Does each rule that stays say why?
   - Can an implementer edit the tests, `gate_checks`, CI, lint or type configuration that judge its work? Report it when the repository does not lock them (`CODEOWNERS` plus a required review).

### 3. Present report and proposed diff

Group findings by confidence (High / Medium / Low) with `file:line`, pattern, why it is dated, and the exact proposed edit.

- **An audit that finds nothing should change nothing** — a clean surface is a valid outcome.
- **Propose before editing** unless the user explicitly asked to apply fixes.
- **Measure after changing:** compare cost, rounds, and defect escapes on real specs rather than assuming a shorter prompt is better.
- **Retest `effort` after a model change:** levels are not equal between models. Start at the new model's default and compare `telemetry.jsonl` rows for the same kind of task.

## Done when

- `sdd-audit.sh` ran and its findings + empirical friction/telemetry summary are reported.
- Every proposed edit preserves deterministic checks, security controls, and final gates, and awaits user approval before applying (unless pre-authorized).
