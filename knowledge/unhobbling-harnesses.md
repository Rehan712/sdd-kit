# Unhobbling agent harnesses

**Cue:** a spec adds or edits kit skills, agents, prompts, dispatch loops, or harness scripts — or after a frontier model upgrade.

Agent harnesses balance adding structure against getting out of frontier models' way. Rules written to patch older model gaps become pure cost and rigidity on newer generations. Re-audit with `scripts/sdd-audit.sh` (or `/sdd:audit`) on every model upgrade.

## Principles

1. **Verify finished work against clear criteria.** Run deterministic checks (`spec-run.sh`, `spec-gate.sh`, `sdd-analyze.sh`) and final adversarial gates (`opponent`, `reality-check`) with bounded retries. Avoid checkless verification rituals ("double-check your work") and redundant intermediate reviews.
2. **Use `effort`, not boosters.** Control reasoning depth with `models.yml` `effort` rather than ALL-CAPS shouting (`IMPORTANT`, `MUST`, `CRITICAL`) or scripted reasoning scaffolds (`<scratchpad>`, "think step by step").
3. **Give goals, reasons, and criteria over fixed choreography.** Keep exact scripts only for fragile operations (worktree guard, git/release checks, deterministic state mutations). For open-ended work, explain *why* constraints exist and let the model match surrounding codebase idioms.
4. **Prefer general tools plus structural boundaries.** Keep narrow scripts where they enforce a hard boundary (`scout-guard.sh`, `spec-pr.sh`, `spec-gate.sh`) or deterministically replace fragile LLM bookkeeping (`spec-graph.sh`, `spec-brief.sh`).
5. **Calibrate delegation instead of mandating it.** Delegate to subagents when parallelism (`[P]` batches), model-tier separation or `[hard]` escalation, project-local custom agents, or context isolation (large sweeps/logs) pays. Avoid mandatory cold spawns for small single-task edits or targeted reads you will re-read anyway.
6. **Surface real resource signals and friction.** Show unattended runs their real date, verification policy, iteration limit, and wall-clock `--time-budget` so they can pace and parallelize. Record environment/tool friction via `scripts/spec-report.sh` (never secrets) and review `telemetry.jsonl` + `harness-reports.jsonl` in `/sdd:retro` and `/sdd:audit`.
7. **Enforce the rules you can't take back.** Ask of every always/never rule: if the model gets this wrong once, can it be undone? If not, a sentence is not enough: put a script, hook, deny rule or CI check behind it. A rule that stays as text says why.
8. **Protect what decides passing.** An agent that can edit the checks can pass them. Implementers don't delete, skip or relax existing tests, `gate_checks`, CI, lint or type configuration unless the task asks for it, and the opponent looks for loosened ones. Only the repository host can lock them: `CODEOWNERS` plus a required review.
9. **Keep reviews finite.** Bound the rounds, and cap a reviewer's nits (Anthropic's example is five) so small points do not become rounds of their own.
10. **Retest on a model change.** Effort levels do not carry over: start at the new model's default and compare `telemetry.jsonl` rows for the same kind of task. Run a prompt that works today on both models before switching.

Sources: Anthropic's [Unhobbling agent harnesses](https://claude.dev/blog/unhobbling-agent-harnesses/) (8 Dec 2026), [Rethinking Claude Code best practices](https://claude.dev/blog/rethinking-claude-code-best-practices/) (16 Dec 2026) and [Getting the most out of Opus 5.6](https://claude.dev/blog/getting-the-most-out-of-opus-5-6/) (21 Dec 2026).

## Keep list — never remove in an audit

- **Deterministic checkers & state scripts:** `sdd-analyze.sh`, `spec-ac-coverage.sh`, `spec-evidence.sh`, `spec-gate.sh`, `spec-pr.sh`, `spec-graph.sh`, `spec-brief.sh`.
- **Structural safety boundaries:** `scout-guard.sh`, read-only reviewer `disallowedTools`, worktree branch guard.
- **Independent final gates & security authority:** `opponent`, `reality-check`, and `security-reviewer` stay isolated, read-only, fresh-context subagents.
- **Author-only context:** product domain facts, architecture invariants, tool contracts, and the *reasons* behind constraints.
