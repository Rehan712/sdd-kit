# CLI subagent delegation — what each CLI actually does

**Cue:** a spec changes how the kit hands work to a subagent on Codex, Copilot, or Antigravity, or relies on a model or effort pin reaching one.

Empirical, headless probes on installed binaries; transcripts in
`sdd-kit-public/001`'s `notes/`. Update this file when a CLI version changes
the picture — every claim below is version-stamped. (learned: sdd-kit-public/001)

## Codex CLI (codex-cli 0.144.4, `multi_agent` stable+on) — 2026-07-14

**Finding: works** — with one docs delta. (The binary auto-updated mid-session:
early uncaptured probes may have run 0.144.1; the captured probe's banner says
v0.144.4, and conclusions were identical throughout.)

- Custom agents = one TOML per agent in `~/.codex/agents/` (personal) or
  `<repo>/.codex/agents/` (project). Both scopes spawn headlessly via
  `codex exec` when the prompt (or skill text) says to delegate by NAME:
  `collab: Wait` → child rollout → result relayed to the parent.
- `developer_instructions` load: a spawned kit opponent self-described as an
  independent adversarial reviewer with a default-negative verdict.
- **Docs delta:** per-agent `model` is documented but NOT honored on 0.144.4 —
  every child ran the session default (`gpt-5.6-terra`), never the pinned
  `gpt-5.6-sol`. Keep emitting the keys (harmless, future-binding), promise
  only fresh context + instructions; the model lever stays
  `codex --profile sdd-<tier>`.
- Enumeration ("which agents do you have?") is not a capability — replies
  "None"/"root" even with agents installed. Always delegate by name.

### Addendum: spawn mechanics + subagent permissions (codex-cli 0.144.4) — 2026-07-15

Probes: scratch-repo `codex exec` spawns with a marker agent
(`nickname_candidates` as the plaintext loaded-or-not observable), child
rollout `turn_context` inspected for effective `sandbox_policy` /
`approval_policy`.

- **`agent_type` selects the agent — `task_name` is only a label.** The
  `spawn_agent` schema is `message`, `task_name`, `agent_type`, `model`,
  `reasoning_effort`, `service_tier`, `fork_turns`, `fork_context`. A spawn
  with `task_name="sdd-opponent"` but no `agent_type` runs a GENERIC child
  that never loads the persona (captured: generic nickname, instructions
  ignored). The generated preambles now say `agent_type` explicitly.
- **Per-agent TOML permission keys are documented-shaped but NOT honored,
  like `model`:** an agent TOML carrying `sandbox_mode = "workspace-write"` +
  `approval_policy = "never"` parsed cleanly, loaded (nickname bound), and
  the child still ran the parent session's `read-only` / `on-request`.
- **Spawn-time permission args don't exist:** passing `approval_policy` to
  `spawn_agent` is a hard error — `unknown field 'approval_policy'`.
- **What DOES work: subagents inherit the parent session's configured
  policy.** A session launched `codex --profile permprobe` whose profile file
  set `approval_policy = "never"` + `sandbox_mode = "workspace-write"` spawned
  children running exactly that policy (child `turn_context` captured). The
  kit therefore emits `codex_sandbox` / `codex_approval` from models.yml into
  the `sdd-<tier>.config.toml` profiles — launching `codex --profile
  sdd-<tier>` is the one lever that stops per-command approval prompts in
  kit subagents. The TUI's in-session permission toggle does NOT propagate
  to subagents; only session-start config does.

## Copilot CLI (1.0.70) — 2026-07-14

**Finding: works** — including the model pin.

- Custom agents = `.github/agents/*.agent.md` (project) or
  `~/.copilot/agents/` (personal; where the SDD kit installs). Both scopes
  hand off headlessly. Abridged transcript of the captured probe (full
  capture: spec-run block `T010o1` in `sdd-kit-public/001`'s
  `notes/evidence.md`, sha256:3f5e4d23af7d) — agent profile pinned
  `model: gpt-5.6-terra`, prompt asked the plain session to hand off:

  ```text
  $ copilot -p "Hand this task off to the sdd-proto-hard custom agent:
    'confirm readiness'. Report exactly what it returned." --allow-all --no-color

  ● Sdd-proto-hard(gpt-5.6-terra) confirm readiness
    └ Agent started in background with agent_id: confirm-readiness.

  <system_notification>Background agent confirm-readiness completed</system_notification>

  ● Read (Sdd-proto-hard agent — confirm readiness)
    └ Completed

  The sdd-proto-hard agent returned:
  **`ESCALATED-BY-PROTO`**
  ```

- **Per-agent `model:` frontmatter IS honored — discriminating capture.**
  One session (spec-run block `T010o4`, sha256:ed3cb1d6e84c) handed off to
  three agents at once: pins `claude-sonnet-5`, `gpt-5.6-terra`, and an
  invalid id produced spawn lines `Sdd-proto-a(claude-sonnet-5)`,
  `Sdd-proto-b(gpt-5.6-terra)`, `Sdd-proto-x(claude-sonnet-4.6)` — two
  distinct valid pins yielded two distinct child models in the same session
  (no single session default can explain that), and the invalid pin fell
  back to `claude-sonnet-4.6`, visible in its spawn line. (An uncaptured
  first probe also printed a textual warning on the invalid-id fallback;
  treat the wording as anecdote, the fallback itself is captured.)
- Handoffs run as background agents — spawned in parallel when asked — and
  the parent waits and reports each reply.

## Antigravity CLI (agy 1.5.19) — 2026-11-28

**Finding: works** — including explicit native `tools:` enforcement and `pro`/`flash`/`inherit` tier pinning.

- Custom agents = Markdown files with YAML frontmatter in `~/.gemini/config/agents/<name>.md` (personal, shared by Antigravity CLI, Antigravity App 2.0, and IDE extensions) or `<repo>/.agents/agents/<name>.md` (workspace).
- Setting `subagent: true` and `mainAgent: false` makes them spawnable in parallel via `invoke_subagent` (`TypeName="<name>"`) without appearing in `agy agents` main-agent pickers.
- **Explicit native `tools:` are honored and required.** An omitted `tools` list falls back to a small read-only default, and misspelled tool names can cause subagents to hang. Verified non-hanging native tool lists:
  - Read-only (`sdd-opponent`, `sdd-reality-check`, `sdd-security-reviewer`, `sdd-scout`): `tools: [read_file, run_command, manage_task, search_web]` (no `edit_file` or `write_file`). These subagents keep `run_command` to run verification commands, `git diff`, and `rg`; Antigravity does not currently wire a per-agent `PreToolUse` shell guard like Claude's `scout-guard.sh`, so shell read-only discipline relies on the persona instructions.
  - Read-write (`sdd-test-engineer`, `sdd-implement-hard`): `tools: [read_file, edit_file, write_file, run_command, manage_task, search_web]`.
- **Per-agent `model:` tiers (`pro`, `flash`, `inherit`) ARE honored — discriminating capture.** From a `gemini-4-hydrogen-low` headless parent (`agy -p ... --output-format stream-json --dangerously-skip-permissions`), spawning both `sdd-probe-ro` (`model: flash`) and `sdd-probe-rw` (`model: pro`) in parallel ran the child sessions on `gemini-4-hydrogen-tiered-high` and `gemini-4-hydrogen-tiered-xhigh` respectively.
- **Headless `--model` + `--effort` conflict rule:** base model slugs (`--model gemini-4-hydrogen --effort high`) compose cleanly (exit 0); effort-suffixed slugs (`--model gemini-4-hydrogen-medium --effort high`) and fixed-budget Orchestrator slugs (`--model gemini-pro-orchestrator-neon --effort high`) fail with exit 1, so `spec-dispatch.sh` omits `--effort` when `antigravity_model` already fixes effort.
- **Read-only auth probe:** `agy models </dev/null` exits 0 with 0 turns and 0 tokens when authenticated and exits 1 immediately with `Error: Please sign in to view available models` when unauthenticated (whereas `agy -p /model` hangs 60s waiting for interactive OAuth login when unauthenticated).

## What this means for the kit

- Codex: gates + escalation run as true subagents (shipped by
  `sdd-kit-public/001` — `build-adapters.sh` generates the TOMLs).
- Antigravity: gates, `security-reviewer`, `sdd-scout`, `test-engineer`, and
  `implement-hard` run as true subagents (`build-adapters.sh` generates
  `~/.gemini/config/agents/sdd-*.md` with native `tools:` and `pro`/`flash`/`inherit`
  tiers), and `spec-dispatch.sh` dispatches headless `agy -p` runs directly.
- Copilot: delegation is proven end-to-end, so the persona-pass preamble is a
  choice, not a necessity — wiring the gates/escalation through
  `~/.copilot/agents/` handoffs is a ready follow-up spec. Until it ships,
  Copilot adapters keep the persona-pass with this file as the pointer.
