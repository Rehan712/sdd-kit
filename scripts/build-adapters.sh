#!/usr/bin/env bash
# build-adapters.sh — generate Codex, Copilot, Cursor and Antigravity adapters from the canonical skills.
#
# Instead of hand-maintaining diverging copies, this script generates each
# adapter as:
#
#   adapted frontmatter  +  a per-CLI adaptation preamble  +  the skill body
#
# Copilot's preamble reinterprets subagent delegation as persona passes
# (the kit doesn't wire Copilot's custom-agent handoff yet — proven possible,
# see knowledge/cli-subagent-delegation.md; wiring it is a follow-up).
# Codex CLI and Antigravity have real subagents: their preambles instruct
# delegation to the kit-generated subagents below, with the persona-pass as
# fallback. Re-run after any skill change (setup.sh calls this).
#
# Installs to (in EVERY codex home: ~/.codex plus any ~/.codex_* directory —
# the `CODEX_HOME=~/.codex_gym codex` alternate-profile pattern):
#   <codex-home>/skills/sdd-<phase>/SKILL.md    (if the home exists)
#   <codex-home>/agents/sdd-{opponent,reality-check,implement-hard}.toml
#                                               (if the home exists + models.yml)
#   ~/.copilot/agents/sdd-<phase>.agent.md      (if ~/.copilot exists)
#   plus copies of the gate personas for Copilot.
#   ~/.cursor/skills/sdd-<phase>/SKILL.md        (if ~/.cursor exists)
#   ~/.gemini/config/skills/sdd-<phase>/SKILL.md (Antigravity pointer + preamble, < 24 KB; if ~/.gemini/config exists)
#   ~/.gemini/config/agents/sdd-{opponent,reality-check,security-reviewer,scout,test-engineer,implement-hard}.md
#                                               (Antigravity custom subagents; if ~/.gemini/config exists)
#
# Model policy (models.yml, optional): each phase's tiered model is applied
# the way each CLI allows —
#   Copilot:     `model:` pinned in the generated agent frontmatter (per-agent
#                effort isn't supported; the preamble tells the agent to ask for
#                `--effort` when the session doesn't match).
#   Codex:       sessions pin models via per-tier profile files
#                (<codex-home>/sdd-<tier>.config.toml — `codex --profile sdd-<tier>`);
#                the gates and [hard]-escalation pin theirs via the generated
#                subagent TOMLs (per-agent model + model_reasoning_effort).
#   Antigravity: pointer skills state the phase's `antigravity_model` +
#                `antigravity_effort` (`agy --model ... --effort ...` or `/model`
#                + `/effort`); custom subagents pin `pro` / `flash` / `inherit`
#                in their frontmatter.
#
# Usage: build-adapters.sh [--help]

set -euo pipefail

KIT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$KIT_DIR/scripts/lib.sh"

init_colors

[[ "${1:-}" == "--help" || "${1:-}" == "-h" ]] && { usage_from_header "$0"; exit 0; }

# Every Codex home on this machine: ~/.codex plus any ~/.codex_* sibling
# (the `CODEX_HOME=~/.codex_gym codex` alternate-profile pattern). Adapters
# install into each so alternate profiles get the same skills, subagents,
# and tier profiles on every rebuild. Expand with the ${arr[@]+...} guard —
# empty arrays trip `set -u` on bash 3.2 (macOS /bin/bash).
CODEX_HOMES=()
for _ch in "$HOME/.codex" "$HOME"/.codex_*; do
  [[ -d "$_ch" ]] && CODEX_HOMES+=("$_ch")
done
# codex_label <home> — short display tag: `codex` for ~/.codex, else e.g.
# `codex(.codex_gym)` so multi-home output stays attributable.
codex_label() {
  [[ "$1" == "$HOME/.codex" ]] && echo "codex" || echo "codex(${1##*/})"
}

# Skill-only CLIs, as <cli>|<user skills dir>: Cursor loads plain SKILL.md
# pointers without kit-wired delegation. Antigravity has its own adapter +
# subagent path under ~/.gemini/config below.
SKILL_HOMES=()
[[ -d "$HOME/.cursor" ]] && SKILL_HOMES+=("cursor|$HOME/.cursor/skills")

ANTIGRAVITY_HOME=""
[[ -d "$HOME/.gemini/config" ]] && ANTIGRAVITY_HOME="$HOME/.gemini/config"

CODEX_PREAMBLE='> **Codex adaptation.** Wherever this skill says to delegate to an agent, do this:
> - **Spawning a kit subagent** — pass its name as the `agent_type` argument of
>   `spawn_agent` (e.g. `agent_type="sdd-opponent"`). `task_name` is only a display
>   label — it does NOT select the agent, and a spawn without `agent_type` runs a
>   generic child that never loads the persona. Subagents inherit this SESSION'\''s
>   configured sandbox/approval policy (per-agent TOML permission keys are not
>   honored by installed Codex) — for unattended gate runs, launch the session as
>   `codex --profile sdd-<tier>` so the kit profile'\''s policy applies.
> - **Gates (opponent / reality-check)** — delegate the gate to the kit subagent
>   `sdd-opponent` / `sdd-reality-check` (`~/.sdd` generates them into `~/.codex/agents/`);
>   it reviews with fresh context — never grade your own work when the subagent exists.
>   If it is not installed, fall back to adopting the persona file as a DISTINCT review
>   pass — fresh read of the diff, that persona'\''s checklist, report format, and default
>   adversarial verdict — and over-correct toward suspicion. Never skip a gate.
> - **Escalation** — a task marked `[hard]`, any failed-acceptance retry, and every gate
>   follow-up (`T###o*`/`T###a*`) is delegated to the `sdd-implement-hard` subagent:
>   fresh context + the escalation brief. (Its TOML pins the reasoning-tier model, which
>   applies where the installed Codex honors per-agent model fields; otherwise the model
>   lever is running the session as `codex --profile sdd-reasoning`.) Not installed →
>   do it yourself and say so in the task notes.
> - **Stack experts** — read the named agent file under `~/.sdd/agents/` and the matching
>   overlay under `~/.sdd/templates/stack-overlays/` — plus the style guide that overlay
>   names under `~/.sdd/templates/style-guides/` — and apply them as your senior-reviewer
>   lens while you do the work yourself.
> - **Orchestrated mode (--all)** — run the task loop yourself, one task at a time, in
>   dependency order, delegating per the rules above.
> - **Scouts (`sdd-scout`)** — no scout subagent is generated for this CLI: do that
>   read-only recon yourself, same rules (search with `rg` when installed, else `grep`;
>   cite `path:line`, name what you could not find).
> - **Ponytail** — where the skill names `ponytail:ponytail` / `ponytail:ponytail-review`,
>   use the ponytail plugin'\''s skills when it is installed on this CLI; otherwise the
>   rule as written in the skill applies on its own.
> - **Official skills and reviews** — vendor skills (`aws-core`, `stripe`, `ui-ux-pro-max`,
>   the Next.js workflow skills) load under the names this CLI lists them by. Where a
>   skill or persona names Claude Code'\''s `code-review`, run Codex'\''s built-in review
>   instead — `codex review --base <base branch>` from the worktree, or `/review` — and
>   treat its findings as leads. Codex ships no `security-review`: the security-reviewer
>   checklist is the pass.'

# The persona-pass rules every CLI without kit-wired delegation shares.
SINGLE_AGENT_RULES='> - **Stack experts** — read the named agent file under `~/.sdd/agents/` and the matching
>   overlay under `~/.sdd/templates/stack-overlays/` — plus the style guide that overlay
>   names under `~/.sdd/templates/style-guides/` — and apply them as your senior-reviewer
>   lens while you do the work yourself.
> - **Gates (opponent / reality-check)** — adopt the persona file as a DISTINCT review pass:
>   fresh read of the diff, that persona'\''s checklist and report format, its default
>   adversarial verdict. You are grading work you may have written, so over-correct toward
>   suspicion. Never skip a gate because you cannot spawn it.
> - **Orchestrated mode (--all)** — run the task loop yourself, one task at a time, in
>   dependency order; everything else in the skill still applies.
> - **Scouts (`sdd-scout`)** — do that read-only recon yourself, same rules (search with
>   `rg` when installed, else `grep`; cite `path:line`, name what you could not find).
> - **Ponytail** — where the skill names `ponytail:ponytail` / `ponytail:ponytail-review`,
>   use the ponytail plugin'\''s skills when it is installed on this CLI; otherwise the
>   rule as written in the skill applies on its own.
> - **Official skills and reviews** — vendor skills (`aws-core`, `stripe`, `ui-ux-pro-max`,
>   the Next.js workflow skills) load under the names this CLI lists them by. `code-review`
>   and `security-review` are Claude Code built-ins: where they are absent, the persona'\''s
>   own checklist is the pass.'

COPILOT_PREAMBLE='> **Single-agent adaptation.** The SDD kit does not yet wire delegation on this CLI
> (Copilot'\''s custom-agent handoff is proven — see `~/.sdd/knowledge/cli-subagent-delegation.md`
> — wiring it is a planned follow-up). Until then, wherever this skill says to delegate
> to an agent (a stack expert, the sdd-orchestrator, the opponent or reality-check gate),
> do this instead:
'"$SINGLE_AGENT_RULES"

# Cursor: the same rules, without Copilot's handoff note.
SKILL_ONLY_PREAMBLE='> **Single-agent adaptation.** The SDD kit does not wire subagent delegation on this
> CLI. Wherever this skill says to delegate to an agent (a stack expert, the
> sdd-orchestrator, the opponent or reality-check gate), do this instead:
'"$SINGLE_AGENT_RULES"

ANTIGRAVITY_PREAMBLE='> **Antigravity adaptation.** Wherever this skill says to delegate to an agent or use a Claude-specific tool, do this:
> - **Spawning a kit subagent** — call `invoke_subagent` with the agent'\''s exact `TypeName`
>   (e.g. `TypeName="sdd-opponent"`). Subagents run asynchronously and notify you when done —
>   end your turn without polling and wait for their reply.
> - **Gates (`opponent` / `reality-check`)** — delegate to `sdd-opponent` / `sdd-reality-check`
>   (`~/.gemini/config/agents/`); fresh-context, read-only review — never grade your own work
>   when the subagent exists. If it is absent, fall back to adopting the persona file as a
>   distinct review pass and over-correct toward suspicion. Never skip a gate.
> - **Security pass (`security-reviewer`)** — delegate to `sdd-security-reviewer` (read-only).
>   If absent, read `~/.sdd/agents/security-reviewer.md` and run its checklist yourself.
> - **Scouts (`sdd-scout`)** — use `sdd-scout` (`model: flash`, read-only tools — search with `rg`
>   when installed, else `grep`; cite `path:line`, name unknowns) when recon pays (broad search,
>   log digests, unfamiliar APIs); do 1–2 known-path lookups directly. If absent, use `research`
>   or do recon yourself.
> - **Tests (`test-engineer`)** — use `sdd-test-engineer` when writing a new acceptance-test suite
>   or wiring a test harness; add straightforward tests alongside the code directly.
> - **Escalation** — any `[hard]` task, failed-acceptance retry, or gate follow-up (`T###o*`/`T###a*`)
>   is delegated to `sdd-implement-hard` (`model: pro`, fresh context + escalation brief). If
>   absent, do it yourself and say so in the task notes.
> - **Stack experts** — read the named agent file under `~/.sdd/agents/` and the matching
>   overlay under `~/.sdd/templates/stack-overlays/` — plus the style guide that overlay names
>   under `~/.sdd/templates/style-guides/` — and apply them while implementing (or spawn parallel
>   `self` subagents with the brief + persona paths for `[P]` batches).
> - **Orchestrated mode (`--all`)** — walk `spec-graph.sh next` in dependency order yourself,
>   delegating gates, security, scouts, tests, and escalations per the rules above.
> - **Tools & interaction** — map `AskUserQuestion` to `ask_question`; map `Read`/`Edit`/`Write`/`Bash`
>   to `read_file`/`edit_file`/`write_file`/`run_command`.
> - **Ponytail & Official skills** — load vendor skills (`ponytail`, `aws-core`, `stripe-best-practices`,
>   Next.js workflow skills, `ui-ux-pro-max`) under the names this session lists them by.
>   `code-review` and `security-review` are Claude Code built-ins: where absent, the persona'\''s
>   own checklist is the pass.
> - **STATUS.md** — Antigravity holds the spec: record `active_tool: antigravity` wherever the
>   canonical skill says `claude`.'

# skill_pointer <cli> <name> <description> [sdd] — a skill-only CLI's adapter:
# a short SKILL.md that sends the session to the canonical file in the hub
# rather than embedding it. Antigravity loads only the first 24000 bytes of a
# skill body, which large skills can approach or exceed, and a pointer cannot go stale. With
# `sdd`, the persona-pass rules follow. The description is written as a
# double-quoted YAML scalar: several contain `: `, which a strict parser
# rejects in a plain one.
skill_pointer() {
  local cli="$1" name="$2" desc="$3"
  desc="${desc//\\/\\\\}"; desc="${desc//\"/\\\"}"
  printf -- '---\nname: %s\ndescription: "%s"\n---\n\n' "$name" "$desc"
  cat <<EOF
# $name

This skill's instructions live in the SDD kit hub. Read
\`~/.sdd/skills/$name/SKILL.md\` now, in full — to its last line, in as many
reads as it takes — and follow it as this skill. Relative paths in it
(\`references/...\`) are relative to that file.
EOF
  [[ "${4:-}" == sdd ]] || return 0
  # The backticks are literal markdown, not a command substitution.
  # shellcheck disable=SC2016
  printf '\n%s\n> - **STATUS.md** — this CLI holds the spec: record `active_tool: %s` wherever\n>   that file says to record `claude`.\n' \
    "$SKILL_ONLY_PREAMBLE" "$cli"
}

# frontmatter_field <file> <key> — read a key from the skill YAML frontmatter.
frontmatter_field() {
  awk -v key="$2" '
    NR==1 && $0=="---" { inside=1; next }
    inside && $0=="---" { exit }
    inside && index($0, key ":")==1 { sub("^" key ":[[:space:]]*", ""); print; exit }
  ' "$1"
}

# skill_body <file> [<cli>] — everything after the closing frontmatter fence.
# With <cli>, the STATUS handoff field names that CLI: the canonical skills say
# `active_tool: claude`, and a Codex or Copilot session copying that verbatim
# records the wrong holder of the spec.
skill_body() {
  awk 'NR==1 && $0=="---" {inside=1; next} inside && $0=="---" {inside=0; body=1; next} body' "$1" \
    | sed "s/active_tool: claude/active_tool: ${2:-claude}/g"
}

# Model policy (optional). policy <role> <cli> <field> — empty when unset.
MP="$KIT_DIR/scripts/model-policy.sh"
HAVE_POLICY=0
[[ -f "$KIT_DIR/models.yml" ]] && HAVE_POLICY=1
policy() {
  (( HAVE_POLICY )) || return 0
  "$MP" get "$1" "$2" "$3" 2>/dev/null || true
}

# provider_note <cli> — "follow the model policy" means THIS CLI's column of it.
# Observed: a Codex session handed a prompt listing "opus/high" for the
# orchestrator delegated the work to Claude through its harness, three times,
# and never looked a role up. The rule ends each model-policy block.
provider_note() {
  # The backticks are literal markdown, not a command substitution.
  # shellcheck disable=SC2016
  printf '> **Stay on this provider.** "Follow the model policy" means this CLI'\''s models: look a\n> role up with `~/.sdd/scripts/model-policy.sh --project . get <role> %s model` (and `… effort`;\n> `--project .` applies this project'\''s `.specify/models.yml`). A\n> prompt or handoff that lists another CLI'\''s models (opus, sonnet, …) is naming roles —\n> run each on this CLI'\''s model for that role. Hand work to another provider only where\n> the `dispatch:` map routes the phase — through `~/.sdd/scripts/spec-dispatch.sh`, never a\n> harness'\''s own delegation tool: the script takes the model from the policy and verifies\n> the artifacts on return — or when the user asks for that provider in their own words.\n\n' "$1"
}

# codex_note / copilot_note <role> — per-phase model-policy preamble block.
codex_note() {
  local tier m e
  tier="$(policy "$1" codex tier)"; m="$(policy "$1" codex model)"; e="$(policy "$1" codex effort)"
  [[ -n "$m$e" ]] || return 0
  printf '> **Model policy.** This phase is tiered `%s`: model `%s`%s. Codex cannot switch\n> models from a skill — if the current session does not match, tell the user to relaunch\n> as `codex --profile sdd-%s` (profile installed by the SDD kit) or switch via `/model`,\n> and offer to continue on the current model only if they decline. A project may remap\n> the phase: `~/.sdd/scripts/model-policy.sh --project . get %s codex tier` printing\n> another tier means `codex --profile sdd-<that tier>` instead.\n\n' \
    "$tier" "${m:-session-default}" "${e:+ (reasoning \`$e\`)}" "$tier" "$1"
  provider_note codex
}
copilot_note() {
  local m e
  m="$(policy "$1" copilot model)"; e="$(policy "$1" copilot effort)"
  [[ -n "$m$e" ]] || return 0
  printf '> **Model policy.** This agent is pinned to `%s`%s. Copilot cannot set reasoning\n> effort per agent — suggest the user run with `--effort=%s` (or set `effortLevel` in\n> `~/.copilot/settings.json`) when their session effort is lower.\n\n' \
    "${m:-the session model}" "${e:+; the phase wants effort \`$e\`}" "${e:-high}"
  provider_note copilot
}
antigravity_note() {
  local tier m e effort_flag=""
  tier="$(policy "$1" antigravity tier)"; m="$(policy "$1" antigravity model)"; e="$(policy "$1" antigravity effort)"
  [[ -n "$m$e" ]] || return 0
  if [[ -n "$e" ]]; then
    case "$m" in
      *-low|*-medium|*-high|*-xhigh|*-max|gemini-pro-orchestrator*) ;;
      *) effort_flag=" --effort $e" ;;
    esac
  fi
  printf '> **Model policy.** This phase is tiered `%s`: model `%s`%s. Switch with `/model`%s\n> (or launch `agy%s%s`), and apply any project `.specify/models.yml` override via\n> `~/.sdd/scripts/model-policy.sh --project . get %s antigravity model`.\n\n' \
    "$tier" "${m:-session-default}" "${e:+ (effort \`$e\`)}" "${e:+ + \`/effort $e\`}" \
    "${m:+ --model $m}" "$effort_flag" "$1"
  provider_note antigravity
}

# antigravity_skill_pointer <name> <description> [sdd] — pointer skill (< 24 KB)
# carrying the Antigravity delegation preamble and model-policy block inline.
antigravity_skill_pointer() {
  local name="$1" desc="$2"
  desc="${desc//\\/\\\\}"; desc="${desc//\"/\\\"}"
  printf -- '---\nname: %s\ndescription: "%s"\n---\n\n' "$name" "$desc"
  cat <<EOF
# $name

This skill's instructions live in the SDD kit hub. Read
\`~/.sdd/skills/$name/SKILL.md\` now, in full — to its last line, in as many
reads as it takes — and follow it as this skill. Relative paths in it
(\`references/...\`) are relative to that file.
EOF
  [[ "${3:-}" == sdd ]] || return 0
  printf '\n%s\n\n' "$ANTIGRAVITY_PREAMBLE"
  antigravity_note "${name#sdd-}"
}

# implement_hard_instructions — shared escalation brief for Codex + Antigravity.
implement_hard_instructions() {
  cat <<'EOF'
You are the SDD kit's escalation implementer, spawned for a task marked
[hard], a failed-acceptance retry, or a gate follow-up (T###o*/T###a*).
Work only in the worktree named in your brief; before the first edit,
`git rev-parse --abbrev-ref HEAD` there must print the spec branch you were
given — anything else: stop and report, don't edit.
Implement exactly the quoted task: the smallest change satisfying its
*Acceptance:* and *Refs:*. Transcribe the plan's pattern anchors and internal
seams verbatim — never re-derive or redesign them.
Smallest complete change: reuse the anchor and existing helpers before
writing anything new; no abstraction, option or dependency the task did not
ask for. If the ponytail skill is installed, load it first.
New and changed lines follow the style guide the stack overlay names
(~/.sdd/templates/style-guides/); project lint/format config and the file
being edited win, and lines the task does not touch are never restyled.
Run the task's *Verify:* command and return: the files you changed, the
command, and its output pasted verbatim. A reply without pasted output is a
failed task. Unknowns: surface them — never guess silently.
EOF
}

# antigravity_subagent_model <role> — map a role's policy tier/model/effort to
# Antigravity's supported subagent frontmatter values (pro | flash | inherit).
antigravity_subagent_model() {
  (( HAVE_POLICY )) || { echo inherit; return 0; }
  local tier m e
  tier="$(policy "$1" antigravity tier)"
  [[ -n "$tier" ]] || { echo inherit; return 0; }
  m="$(policy "$1" antigravity model)"
  e="$(policy "$1" antigravity effort)"
  [[ "$m" == "inherit" ]] && { echo inherit; return 0; }
  if [[ -n "$m" ]]; then
    case "$m" in
      *flash*|*-mini|*-mini-*|*lite*|*haiku*) echo flash; return 0 ;;
      *hydrogen*)
        if [[ "$e" == "low" ]]; then echo flash; return 0; fi ;;
      *neon*|*carbon*|*pro*|*opus*) echo pro; return 0 ;;
    esac
    case "$e" in
      high|xhigh|max) echo pro; return 0 ;;
    esac
    [[ "$tier" == "recon" ]] && { echo flash; return 0; }
    echo inherit; return 0
  fi
  case "$e" in
    high|xhigh|max) echo pro; return 0 ;;
  esac
  case "$tier" in
    recon) echo flash; return 0 ;;
    reasoning|implement-hard|security-reviewer|test-engineer) echo pro; return 0 ;;
  esac
  echo inherit
}

# antigravity_subagent_md <name> <ag-model> <tools-csv> <description> <instructions-file>
antigravity_subagent_md() {
  local name="$1" ag_model="$2" tools="$3" desc="$4" instr="$5"
  desc="${desc//\\/\\\\}"; desc="${desc//\"/\\\"}"
  printf -- '---\nname: %s\ndescription: "%s"\nsubagent: true\nmainAgent: false\nmodel: %s\ntools: [%s]\n---\n\n' \
    "$name" "$desc" "$ag_model" "$tools"
  cat "$instr"
}

# codex_subagent_toml <name> <role> <description> <instructions-file> — one
# Codex subagent TOML on stdout: kit marker, identity, the role's tier model +
# effort (keys omitted when that CLI field is unset), and the instructions in
# a multi-line LITERAL string so persona backslashes survive unprocessed. A
# persona containing ''' would silently truncate the literal — fail the build
# loudly instead.
codex_subagent_toml() {
  local name="$1" role="$2" desc="$3" instr="$4" m e
  if grep -qF "'''" "$instr"; then
    echo "  ${RED}✗${RESET} $instr contains ''' — cannot embed in a TOML literal string" >&2
    return 1
  fi
  m="$(policy "$role" codex model)"; e="$(policy "$role" codex effort)"
  desc="${desc//\\/\\\\}"; desc="${desc//\"/\\\"}"   # TOML basic-string escapes
  echo "$TOML_MARKER"
  echo "name = \"$name\""
  echo "description = \"$desc\""
  [[ -n "$m" ]] && echo "model = \"$m\""
  [[ -n "$e" ]] && echo "model_reasoning_effort = \"$e\""
  echo "developer_instructions = '''"
  cat "$instr"
  echo "'''"
}

# stamp_frontmatter <src> <model> — persona copy with `model:` injected (stdout).
stamp_frontmatter() {
  awk -v model="$2" '
    NR==1 && $0=="---" { print; infm=1; next }
    infm && $0=="---" { if (model != "") print "model: " model; print; infm=0; next }
    infm && $0 ~ /^model:/ { next }
    { print }
  ' "$1"
}

TOML_MARKER='# Generated by sdd-kit (build-adapters.sh) from models.yml — do not edit.'
MD_MARKER='<!-- Generated by sdd-kit (build-adapters.sh) -->'
scratch="$(mktemp -d "${TMPDIR:-/tmp}/sdd-adapters.XXXXXX")"
generated="$scratch/generated"
tmp_instr="$scratch/instructions"
stage=''
trap 'rm -rf "$scratch"; if [[ -n "$stage" ]]; then rm -f "$stage"; fi' EXIT

publish_adapter() {
  local dest="$1" marker="$MD_MARKER"
  if [[ -L "$dest" || -L "${dest%/*}" || ( -e "$dest" && ! -f "$dest" ) ]]; then
    echo "preserved non-regular adapter: $dest" >&2; return 0
  fi
  if [[ -f "$dest" ]] && ! cmp -s "$generated" "$dest"; then
    case "$dest" in
      *.toml) [[ "$(head -1 "$dest")" == "$TOML_MARKER" ]] ;;
      # Kits before the marker wrote unmarked adapters; every one names SDD or ~/.sdd.
      *) [[ "$(tail -1 "$dest")" == "$marker" ]] || grep -qE 'SDD|~/\.sdd' "$dest" ;;
    esac || { echo "preserved unmanaged adapter: $dest" >&2; return 0; }
  fi
  if [[ "$dest" != *.toml ]]; then printf '\n%s\n' "$marker" >> "$generated"; fi
  if ! cmp -s "$generated" "$dest"; then
    stage="$(mktemp "${dest%/*}/.sdd-adapter.XXXXXX")"
    cp "$generated" "$stage" && mv -f "$stage" "$dest" || return 1
    stage=''
  fi
  echo "  ${GREEN}✓${RESET} $2"
  built=$((built+1))
}

built=0

for skill_dir in "$KIT_DIR"/skills/sdd-*/; do
  [[ -d "$skill_dir" ]] || continue
  skill_file="$skill_dir/SKILL.md"
  phase="$(basename "$skill_dir")"                 # e.g. sdd-specify
  role="${phase#sdd-}"                             # e.g. specify
  desc="$(frontmatter_field "$skill_file" description)"

  for ch in ${CODEX_HOMES[@]+"${CODEX_HOMES[@]}"}; do
    out="$ch/skills/$phase/SKILL.md"
    mkdir -p "$(dirname "$out")"
    {
      printf -- '---\nname: %s\ndescription: %s\nmetadata:\n  short-description: %s (SDD)\n  cli: codex\n---\n\n' \
        "$phase" "$desc" "${phase#sdd-}"
      printf '%s\n\n' "$CODEX_PREAMBLE"
      codex_note "$role"
      skill_body "$skill_file" codex
    } > "$generated"
    publish_adapter "$out" "$(codex_label "$ch"): $phase"
  done

  if [[ -d "$HOME/.copilot" ]]; then
    out="$HOME/.copilot/agents/$phase.agent.md"
    mkdir -p "$(dirname "$out")"
    cp_model="$(policy "$role" copilot model)"
    cp_model_line=""
    [[ -n "$cp_model" ]] && cp_model_line="model: $cp_model"$'\n'
    {
      printf -- '---\nname: %s\ndescription: %s Invoke with `copilot --agent %s`.\ntools: Read, Write, Edit, Bash\n%s---\n\n' \
        "$phase" "$desc" "$phase" "$cp_model_line"
      printf '%s\n\n' "$COPILOT_PREAMBLE"
      copilot_note "$role"
      skill_body "$skill_file" copilot
    } > "$generated"
    publish_adapter "$out" "copilot: $phase${cp_model:+ (model: $cp_model)}"
  fi

  for sk in ${SKILL_HOMES[@]+"${SKILL_HOMES[@]}"}; do
    out="${sk#*|}/$phase/SKILL.md"
    mkdir -p "$(dirname "$out")"
    skill_pointer "${sk%%|*}" "$phase" "$desc" sdd > "$generated"
    publish_adapter "$out" "${sk%%|*}: $phase"
  done

  if [[ -n "$ANTIGRAVITY_HOME" ]]; then
    out="$ANTIGRAVITY_HOME/skills/$phase/SKILL.md"
    mkdir -p "$(dirname "$out")"
    antigravity_skill_pointer "$phase" "$desc" sdd > "$generated"
    publish_adapter "$out" "antigravity: $phase"
  fi
done

# Non-SDD skills (e.g. architecture skills in skills/): plain adapters — no
# single-agent SDD preamble (they don't delegate to subagents) and no model
# note (they have no SDD role). Their references/ files are NOT copied; the
# generated bodies point at the stable ~/.sdd kit path instead.
for skill_dir in "$KIT_DIR"/skills/*/; do
  [[ -d "$skill_dir" ]] || continue
  name="$(basename "$skill_dir")"
  case "$name" in sdd-*) continue ;; esac
  skill_file="$skill_dir/SKILL.md"
  [[ -f "$skill_file" ]] || continue
  desc="$(frontmatter_field "$skill_file" description)"

  adapted_body="$(skill_body "$skill_file" \
    | sed -e "s|\`references/|\`~/.sdd/skills/$name/references/|g" \
          -e 's|`\.\./|`~/.sdd/skills/|g' \
          -e 's|same skills folder as this skill; paths below are relative to this SKILL.md|installed by the SDD kit; paths below point into ~/.sdd|')"

  for ch in ${CODEX_HOMES[@]+"${CODEX_HOMES[@]}"}; do
    out="$ch/skills/$name/SKILL.md"
    mkdir -p "$(dirname "$out")"
    {
      printf -- '---\nname: %s\ndescription: %s\nmetadata:\n  cli: codex\n---\n\n' "$name" "$desc"
      printf '%s\n' "$adapted_body"
    } > "$generated"
    publish_adapter "$out" "$(codex_label "$ch"): $name"
  done

  if [[ -d "$HOME/.copilot" ]]; then
    out="$HOME/.copilot/agents/$name.agent.md"
    mkdir -p "$(dirname "$out")"
    {
      printf -- '---\nname: %s\ndescription: %s Invoke with `copilot --agent %s`.\ntools: Read, Write, Edit, Bash\n---\n\n' "$name" "$desc" "$name"
      printf '%s\n' "$adapted_body"
    } > "$generated"
    publish_adapter "$out" "copilot: $name"
  fi

  for sk in ${SKILL_HOMES[@]+"${SKILL_HOMES[@]}"}; do
    out="${sk#*|}/$name/SKILL.md"
    mkdir -p "$(dirname "$out")"
    skill_pointer "${sk%%|*}" "$name" "$desc" > "$generated"
    publish_adapter "$out" "${sk%%|*}: $name"
  done

  if [[ -n "$ANTIGRAVITY_HOME" ]]; then
    out="$ANTIGRAVITY_HOME/skills/$name/SKILL.md"
    mkdir -p "$(dirname "$out")"
    antigravity_skill_pointer "$name" "$desc" > "$generated"
    publish_adapter "$out" "antigravity: $name"
  fi
done

# Copilot benefits from local copies of the gate personas (it lists agents by dir).
if [[ -d "$HOME/.copilot" ]]; then
  for persona in opponent.agent.md reality-check.agent.md; do
    role="${persona%.agent.md}"                    # opponent / reality-check
    cp_model="$(policy "$role" copilot model)"
    stamp_frontmatter "$KIT_DIR/agents/$persona" "$cp_model" > "$generated"
    publish_adapter "$HOME/.copilot/agents/$persona" "copilot: $persona (persona copy${cp_model:+, model: $cp_model})"
  done
fi

# Codex per-tier profile files: `codex --profile sdd-<tier>` runs that tier's
# model + reasoning effort. Stale sdd-*.config.toml (removed tiers) are pruned.
if (( HAVE_POLICY )); then
  for ch in ${CODEX_HOMES[@]+"${CODEX_HOMES[@]}"}; do
    keep=""
    while IFS= read -r tier; do
      m="$("$MP" tier "$tier" codex model 2>/dev/null || true)"
      e="$("$MP" tier "$tier" codex effort 2>/dev/null || true)"
      # Optional permission policy for the tier's sessions. Subagents inherit
      # the SESSION's configured sandbox/approval (proven on codex-cli 0.144.4;
      # per-agent TOML keys and spawn args are not honored) — so these profile
      # keys are the one lever that stops gate/escalation subagents from
      # prompting for every command.
      sb="$("$MP" tier "$tier" codex sandbox 2>/dev/null || true)"
      ap="$("$MP" tier "$tier" codex approval 2>/dev/null || true)"
      [[ -n "$m$e$sb$ap" ]] || continue
      out="$ch/sdd-$tier.config.toml"
      {
        echo "$TOML_MARKER"
        echo "# Usage: codex --profile sdd-$tier"
        [[ -n "$m" ]] && echo "model = \"$m\""
        [[ -n "$e" ]] && echo "model_reasoning_effort = \"$e\""
        [[ -n "$sb" ]] && echo "sandbox_mode = \"$sb\""
        [[ -n "$ap" ]] && echo "approval_policy = \"$ap\""
      } > "$generated"
      keep="$keep sdd-$tier.config.toml"
      publish_adapter "$out" "$(codex_label "$ch"): profile sdd-$tier (${m:-session model}${e:+, $e}${sb:+, $sb}${ap:+, approval $ap})"
    done < <("$MP" tiers)
    for f in "$ch"/sdd-*.config.toml; do
      [[ -f "$f" && ! -L "$f" && ! -L "${f%/*}" ]] || continue
      [[ "$(head -1 "$f")" == "$TOML_MARKER" ]] || continue
      case " $keep " in
        *" $(basename "$f") "*) ;;
        *) rm "$f"; echo "  ${DIM}-${RESET} $(codex_label "$ch"): pruned stale $(basename "$f")" ;;
      esac
    done
  done
fi

# Codex subagents: on Codex the gates run as REAL subagents (fresh context —
# no self-grading) and [hard]/retry/follow-up work escalates to a reasoning-
# tier implementer. Generated from the canonical personas + models.yml into
# each codex home's agents/, pruned by the same kit-marker rule as the tier
# profiles. A TOML without the marker is user-authored and is never touched.
for ch in ${CODEX_HOMES[@]+"${CODEX_HOMES[@]}"}; do
  (( HAVE_POLICY )) || break
  mkdir -p "$ch/agents"
  keep_agents=""
  for subagent in \
    "sdd-opponent|opponent|$KIT_DIR/agents/opponent.agent.md" \
    "sdd-reality-check|reality-check|$KIT_DIR/agents/reality-check.agent.md" \
    "sdd-implement-hard|implement-hard|"; do
    name="${subagent%%|*}"; rest="${subagent#*|}"
    role="${rest%%|*}"; persona="${rest#*|}"
    # An unmapped role means the user opted that role out of the policy —
    # generate nothing and let the prune below collect a leftover TOML (the
    # skill preambles fall back to persona-pass / do-it-yourself).
    if [[ -z "$(policy "$role" codex tier)" ]]; then
      echo "  ${DIM}·${RESET} $(codex_label "$ch"): subagent $name skipped (role '$role' not in models.yml)"
      continue
    fi
    if [[ -n "$persona" ]]; then
      desc="$(frontmatter_field "$persona" description)"
      skill_body "$persona" > "$tmp_instr"
    else
      # implement-hard has no persona file (on Claude it is a runtime role);
      # its instructions live in implement_hard_instructions.
      desc="SDD kit escalation implementer: [hard] tasks, failed-acceptance retries, and gate follow-ups (T###o*/T###a*)."
      implement_hard_instructions > "$tmp_instr"
    fi
    out="$ch/agents/$name.toml"
    if codex_subagent_toml "$name" "$role" "$desc" "$tmp_instr" > "$generated"; then
      keep_agents="$keep_agents $name.toml"
      publish_adapter "$out" "$(codex_label "$ch"): subagent $name (role $role)"
    else
      exit 1
    fi
  done
  for f in "$ch"/agents/sdd-*.toml; do
    [[ -f "$f" && ! -L "$f" && ! -L "${f%/*}" ]] || continue
    [[ "$(head -1 "$f")" == "$TOML_MARKER" ]] || continue
    case " $keep_agents " in
      *" $(basename "$f") "*) ;;
      *) rm "$f"; echo "  ${DIM}-${RESET} $(codex_label "$ch"): pruned stale subagent $(basename "$f")" ;;
    esac
  done
done

# Antigravity custom subagents: generated into ~/.gemini/config/agents/ even
# when models.yml is absent (falling back to model: inherit) so gates,
# security-reviewer, scout, test-engineer, and [hard] escalation always run in
# fresh-context subagents with explicit native tool permissions.
if [[ -n "$ANTIGRAVITY_HOME" ]]; then
  mkdir -p "$ANTIGRAVITY_HOME/agents"
  keep_ag_agents=""
  RO_TOOLS="read_file, run_command, manage_task, search_web"
  RW_TOOLS="read_file, edit_file, write_file, run_command, manage_task, search_web"
  for subagent in \
    "sdd-opponent|opponent|$RO_TOOLS|$KIT_DIR/agents/opponent.agent.md" \
    "sdd-reality-check|reality-check|$RO_TOOLS|$KIT_DIR/agents/reality-check.agent.md" \
    "sdd-security-reviewer|security-reviewer|$RO_TOOLS|$KIT_DIR/agents/security-reviewer.md" \
    "sdd-scout|explore|$RO_TOOLS|$KIT_DIR/agents/sdd-scout.md" \
    "sdd-test-engineer|test-engineer|$RW_TOOLS|$KIT_DIR/agents/test-engineer.md" \
    "sdd-implement-hard|implement-hard|$RW_TOOLS|"; do
    name="${subagent%%|*}"; rest="${subagent#*|}"
    role="${rest%%|*}"; rest="${rest#*|}"
    tools="${rest%%|*}"; persona="${rest#*|}"
    if [[ -n "$persona" ]]; then
      desc="$(frontmatter_field "$persona" description)"
      skill_body "$persona" antigravity > "$tmp_instr"
    else
      desc="SDD kit escalation implementer: [hard] tasks, failed-acceptance retries, and gate follow-ups (T###o*/T###a*)."
      implement_hard_instructions > "$tmp_instr"
    fi
    ag_model="$(antigravity_subagent_model "$role")"
    antigravity_subagent_md "$name" "$ag_model" "$tools" "$desc" "$tmp_instr" > "$generated"
    keep_ag_agents="$keep_ag_agents $name.md"
    publish_adapter "$ANTIGRAVITY_HOME/agents/$name.md" "antigravity: subagent $name (model: $ag_model)"
  done
  for f in "$ANTIGRAVITY_HOME"/agents/sdd-*.md; do
    [[ -f "$f" && ! -L "$f" && ! -L "${f%/*}" ]] || continue
    [[ "$(tail -1 "$f")" == "$MD_MARKER" ]] || continue
    case " $keep_ag_agents " in
      *" $(basename "$f") "*) ;;
      *) rm "$f"; echo "  ${DIM}-${RESET} antigravity: pruned stale subagent $(basename "$f")" ;;
    esac
  done
fi

if (( built == 0 )); then
  echo "  ${DIM}·${RESET} no kit adapters built"
else
  echo "adapters built: $built"
fi
