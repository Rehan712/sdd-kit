# Unhobbling agent harnesses

**Cue:** a spec adds or edits kit skills, agents, prompts, dispatch loops, or harness scripts — or after a frontier model upgrade.

Agent harnesses balance adding structure against getting out of frontier models' way. Rules written to patch older model gaps become pure cost and rigidity on newer generations. Re-audit with `scripts/sdd-audit.sh` (or `/sdd:audit`) on every model upgrade.

## Six principles

1. **Verify finished work against clear criteria.** Run deterministic checks (`spec-run.sh`, `spec-gate.sh`, `sdd-analyze.sh`) and final adversarial gates (`opponent`, `reality-check`) with bounded retries. Avoid checkless verification rituals ("double-check your work") and redundant intermediate reviews.
2. **Use `effort`, not boosters.** Control reasoning depth with `models.yml` `effort` rather than ALL-CAPS shouting (`IMPORTANT`, `MUST`, `CRITICAL`) or scripted reasoning scaffolds (`<scratchpad>`, "think step by step").
3. **Give goals, reasons, and criteria over fixed choreography.** Keep exact scripts only for fragile operations (worktree guard, git/release checks, deterministic state mutations). For open-ended work, explain *why* constraints exist and let the model match surrounding codebase idioms.
4. **Prefer general tools plus structural boundaries.** Keep narrow scripts where they enforce a hard boundary (`scout-guard.sh`, `spec-pr.sh`, `spec-gate.sh`) or deterministically replace fragile LLM bookkeeping (`spec-graph.sh`, `spec-brief.sh`).
5. **Calibrate delegation instead of mandating it.** Delegate to subagents when parallelism (`[P]` batches), model-tier separation or `[hard]` escalation, project-local custom agents, or context isolation (large sweeps/logs) pays. Avoid mandatory cold spawns for small single-task edits or targeted reads you will re-read anyway.
6. **Surface real resource signals and friction.** Show unattended runs their real date, verification policy, iteration limit, and wall-clock `--time-budget` so they can pace and parallelize. Record environment/tool friction via `scripts/spec-report.sh` (never secrets) and review `telemetry.jsonl` + `harness-reports.jsonl` in `/sdd:retro` and `/sdd:audit`.

## Keep list — never remove in an audit

- **Deterministic checkers & state scripts:** `sdd-analyze.sh`, `spec-ac-coverage.sh`, `spec-evidence.sh`, `spec-gate.sh`, `spec-pr.sh`, `spec-graph.sh`, `spec-brief.sh`.
- **Structural safety boundaries:** `scout-guard.sh`, read-only reviewer `disallowedTools`, worktree branch guard.
- **Independent final gates & security authority:** `opponent`, `reality-check`, and `security-reviewer` stay isolated, read-only, fresh-context subagents.
- **Author-only context:** product domain facts, architecture invariants, tool contracts, and the *reasons* behind constraints.
