#!/usr/bin/env bash
# spec-dispatch.sh — run one SDD phase on ANOTHER CLI/provider, headlessly.
#
# The models.yml `dispatch:` map (see models.example.yml) routes a phase to
# the CLI that should run it — e.g. plan on Claude Code, tasks on Codex
# (gpt-5.5), implement on Copilot (claude-sonnet-5). This script is the one
# dispatcher: it resolves the target CLI, builds that CLI's headless
# invocation with the right model/profile/agent from the SAME policy, runs it
# in the right working root, captures the final message into the spec's
# notes/, and verifies the artifacts on return with the kit's deterministic
# checkers (sdd-analyze.sh / spec-evidence.sh). Artifacts are the interface —
# which provider wrote them never weakens the checks.
#
# Single-provider setups never need this script: no `dispatch:` map = every
# phase runs in the CLI you're typing in, exactly as before.
#
# TRUST MODEL: a dispatched run is non-interactive, so the target CLI runs
# with auto-approved tools — Codex inside its own workspace-write sandbox,
# Copilot with --allow-all-tools, Claude with --dangerously-skip-permissions,
# Antigravity (agy) with --dangerously-skip-permissions.
# Running this script IS the approval for that one run; the working root
# (spec worktree for implement) bounds the blast radius. Don't dispatch specs
# you wouldn't let an agent implement unattended.
#
# ACCOUNT: the run uses the target CLI's home in the caller's environment —
# CLAUDE_CONFIG_DIR for Claude, CODEX_HOME for Codex, else that CLI's default
# (~/.claude, ~/.codex, ~/.copilot, ~/.gemini/config). Nothing maps one CLI's account to
# another's: a Codex session dispatching to Claude lands in ~/.claude unless
# CLAUDE_CONFIG_DIR is exported. The home is printed on every run and dry-run.
#
# Dispatchable roles: plan, tasks, implement, retro.
#   specify — never (it's an interview);  review — never (interactive merges).
# Umbrella specs (spec.md `repos:` frontmatter, hub-owned artifacts):
#   plan/tasks/retro dispatch with the HUB as the working root (declared repos
#   are read-only context); implement dispatches ONE repo slice at a time via
#   --repo <name> — that repo's spec worktree is the working root and the run
#   executes only [repo:<name>] tasks, never gate or Ship tasks (those are
#   spec-wide by design). Plain --all on an umbrella spec is refused (exit 5):
#   the orchestrated cross-repo run stays interactive.
#
# Usage:
#   spec-dispatch.sh <role> <spec-dir>            # role: plan|tasks|implement|retro
#   spec-dispatch.sh implement <dir> --task T###  # exactly that task, then stop
#   spec-dispatch.sh implement <dir> --stage <st> # all remaining tasks in stage <st>, then stop
#   spec-dispatch.sh implement <dir> --all        # all remaining tasks
#   spec-dispatch.sh implement <dir> --repo <name> [--task T### | --stage <st> | --all]
#                                                 # umbrella: one repo's slice
#   spec-dispatch.sh <role> <dir> --to <cli>      # override the dispatch: map
#   spec-dispatch.sh <role> <dir> --time-budget N # wall-clock budget in seconds shown to the agent
#   spec-dispatch.sh <role> <dir> --note "<text>" # extra context for the run
#   spec-dispatch.sh <role> <dir> --dry-run       # print the command, run nothing
#   spec-dispatch.sh --help
#
# Exit: 0 = dispatched + artifacts verified; 1 = ran but verification failed;
#       2 = usage; 3 = no dispatch mapping (and no --to); 4 = target CLI or
#       its adapters unavailable; 5 = umbrella implement without --repo (the
#       cross-repo --all never dispatches); 6 = the target CLI exited non-zero
#       (captured output kept either way); 7 = provider usage limit classified.

set -uo pipefail
export LC_ALL=C

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"
MP="$HUB_DIR/scripts/model-policy.sh"
STATUS_SH="$HUB_DIR/scripts/spec-status.sh"
WORKTREE_SH="$HUB_DIR/scripts/spec-worktree.sh"
SYSMAP="$HUB_DIR/scripts/system-map.sh"

init_colors

usage() { usage_from_header "$0"; exit 0; }

ROLE=""
SPEC_ARG=""
TASK=""
STAGE=""
ALL=0
TO=""
NOTE=""
TIME_BUDGET="${SDD_TIME_BUDGET:-}"
DRY=0
REPO_NAME=""

# Keep this replay input lossless. Limit handling must never try to rebuild the
# invocation from flags that the parser has normalized or consumed.
ORIGINAL_CWD="$PWD"
ORIGINAL_ARGV=("$0" "$@")

while (( $# )); do
  case "$1" in
    --help|-h) usage ;;
    --task) shift; (( $# )) && [[ -n "$1" ]] || { echo "--task needs T###" >&2; exit 2; }; TASK="$1" ;;
    --stage) shift; (( $# )) && [[ -n "$1" ]] || { echo "--stage needs a stage name" >&2; exit 2; }; STAGE="$1" ;;
    --all) ALL=1 ;;
    --repo) shift; (( $# )) && [[ -n "$1" ]] || { echo "--repo needs a repo name" >&2; exit 2; }; REPO_NAME="$1" ;;
    --to) shift; (( $# )) && [[ -n "$1" ]] || { echo "--to needs claude|codex|copilot|antigravity" >&2; exit 2; }; TO="$1" ;;
    --time-budget) shift; (( $# )) && [[ -n "$1" ]] || { echo "--time-budget needs a positive integer (seconds)" >&2; exit 2; }; TIME_BUDGET="$1" ;;
    --note) shift; (( $# )) && [[ -n "$1" ]] || { echo "--note needs text" >&2; exit 2; }; NOTE="$1" ;;
    --dry-run) DRY=1 ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *) if [[ -z "$ROLE" ]]; then ROLE="$1"; elif [[ -z "$SPEC_ARG" ]]; then SPEC_ARG="$1"; else echo "unexpected arg: $1" >&2; exit 2; fi ;;
  esac
  shift
done

[[ -n "$ROLE" && -n "$SPEC_ARG" ]] || { usage_from_header "$0" >&2; exit 2; }
if [[ -n "$TIME_BUDGET" ]]; then
  [[ "$TIME_BUDGET" =~ ^[1-9][0-9]*$ ]] || { echo "--time-budget needs a positive integer (seconds), got: $TIME_BUDGET" >&2; exit 2; }
fi

case "$ROLE" in
  plan|tasks|implement|retro) ;;
  specify) echo "specify is an interview — it runs where the user is, never headless" >&2; exit 2 ;;
  review)  echo "review needs interactive judgment (merge decisions) — not dispatchable" >&2; exit 2 ;;
  *) echo "unknown role '$ROLE' (dispatchable: plan, tasks, implement, retro)" >&2; exit 2 ;;
esac
[[ -n "$TASK" && "$ROLE" != "implement" ]] && { echo "--task only applies to implement" >&2; exit 2; }
[[ -n "$STAGE" && "$ROLE" != "implement" ]] && { echo "--stage only applies to implement" >&2; exit 2; }
(( ALL )) && [[ "$ROLE" != "implement" ]] && { echo "--all only applies to implement" >&2; exit 2; }
scope_flags=0
[[ -n "$TASK" ]] && scope_flags=$((scope_flags + 1))
[[ -n "$STAGE" ]] && scope_flags=$((scope_flags + 1))
(( ALL )) && scope_flags=$((scope_flags + 1))
(( scope_flags <= 1 )) || { echo "--task, --stage, and --all are mutually exclusive" >&2; exit 2; }
[[ -n "$REPO_NAME" && "$ROLE" != "implement" ]] && { echo "--repo only applies to implement (umbrella hub phases run spec-wide at the hub)" >&2; exit 2; }

SPEC_DIR="$(cd -- "$SPEC_ARG" 2>/dev/null && pwd)" || { echo "spec dir not found: $SPEC_ARG" >&2; exit 2; }
[[ -f "$SPEC_DIR/spec.md" ]] || { echo "no spec.md in $SPEC_DIR" >&2; exit 2; }
SLUG="$(basename "$SPEC_DIR")"

# Umbrella specs (repos: frontmatter): hub-rooted phases dispatch normally;
# implement dispatches one declared repo's slice at a time (--repo <name>).
UMBRELLA=0
DECLARED_REPOS="$(spec_declared_repos "$SPEC_DIR")"
[[ -n "$DECLARED_REPOS" ]] && UMBRELLA=1

PROJ_ROOT=""
if (( UMBRELLA )); then
  # Umbrella spec dirs live at <hub>/specs/<slug> — refuse anything else.
  [[ "$SPEC_DIR" == "$HUB_DIR/specs/$SLUG" ]] \
    || { echo "umbrella spec ($SLUG declares repos:) must live at $HUB_DIR/specs/$SLUG — got: $SPEC_DIR" >&2; exit 2; }
  if [[ "$ROLE" == "implement" && -z "$REPO_NAME" ]]; then
    echo "umbrella spec ($SLUG): implement dispatches one repo slice at a time — pass --repo <name> (declared: $DECLARED_REPOS)" >&2
    echo "the orchestrated cross-repo run never dispatches — run /sdd:implement --all interactively" >&2
    exit 5
  fi
  # Exact-token match (grep -w treats '-' as a boundary: '--repo alpha' would
  # pass when only 'alpha-api' is declared, then die at repo resolution with a
  # misleading exit 4) — the rule lib.sh's list_has gives every other reader.
  if [[ -n "$REPO_NAME" ]] && ! printf '%s\n' "$DECLARED_REPOS" | tr ' ' '\n' | grep -Fqx "$REPO_NAME"; then
    echo "repo '$REPO_NAME' is not declared by this umbrella spec (declared: $DECLARED_REPOS)" >&2
    exit 2
  fi
else
  [[ -n "$REPO_NAME" ]] && { echo "--repo only applies to umbrella specs (spec.md with repos: frontmatter)" >&2; exit 2; }
  # Project root: <root>/.specify/specs/<slug> — refuse anything shaped differently.
  PROJ_ROOT="$(cd -- "$SPEC_DIR/../../.." && pwd)"
  [[ -d "$PROJ_ROOT/.specify/specs/$SLUG" ]] || { echo "spec dir is not at <project>/.specify/specs/<slug>: $SPEC_DIR" >&2; exit 2; }
fi

# The project whose .specify/models.yml may remap roles and dispatch for this
# run (model-policy.sh --project): the spec's own project, or the repo an
# umbrella implement slice names. Hub-rooted umbrella phases span repos, so
# they stay on the machine policy.
POLICY_PROJECT="$PROJ_ROOT"
if (( UMBRELLA )) && [[ -n "$REPO_NAME" ]]; then
  POLICY_PROJECT="$("$SYSMAP" path "$REPO_NAME" 2>/dev/null)" || POLICY_PROJECT=""
fi
policy() {
  if [[ -n "$POLICY_PROJECT" && -d "$POLICY_PROJECT" ]]; then "$MP" --project "$POLICY_PROJECT" "$@"
  else "$MP" "$@"
  fi
}

# --- resolve the target CLI ---------------------------------------------------

CLI="$TO"
if [[ -z "$CLI" ]]; then
  CLI="$(policy dispatch "$ROLE" 2>/dev/null)" || true
  if [[ -z "$CLI" ]]; then
    echo "no dispatch mapping for '$ROLE' (models.yml dispatch: block, or the project's .specify/models.yml) and no --to given — run the phase locally instead" >&2
    exit 3
  fi
fi
case "$CLI" in
  claude|codex|copilot|antigravity) ;;
  *) echo "unknown CLI '$CLI' (claude|codex|copilot|antigravity)" >&2; exit 2 ;;
esac

# The Codex home the dispatched `codex exec` will itself use: an alternate
# profile home (CODEX_HOME=~/.codex_gym) carries its own adapters and tier
# profiles, and ~/.codex may not exist at all.
CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"

# The home — so the account and its usage pool — the run lands in (ACCOUNT above).
case "$CLI" in
  claude)      TARGET_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ;;
  codex)       TARGET_HOME="$CODEX_DIR" ;;
  copilot)     TARGET_HOME="$HOME/.copilot" ;;
  antigravity) TARGET_HOME="$HOME/.gemini/config" ;;
esac

BIN="$(cli_bin "$CLI")"
command -v "$BIN" >/dev/null 2>&1 || {
  bin_note=""; [[ "$BIN" != "$CLI" ]] && bin_note=" ('$BIN')"
  echo "target CLI '$CLI'$bin_note is not on PATH — install/authenticate it, or drop the dispatch mapping" >&2
  exit 4
}
case "$CLI" in
  codex)       [[ -f "$CODEX_DIR/skills/sdd-$ROLE/SKILL.md" ]] || { echo "codex adapter $CODEX_DIR/skills/sdd-$ROLE missing — run scripts/build-adapters.sh" >&2; exit 4; } ;;
  copilot)     [[ -f "$HOME/.copilot/agents/sdd-$ROLE.agent.md" ]] || { echo "copilot agent ~/.copilot/agents/sdd-$ROLE.agent.md missing — run scripts/build-adapters.sh" >&2; exit 4; } ;;
  antigravity) [[ -f "$HOME/.gemini/config/skills/sdd-$ROLE/SKILL.md" ]] || { echo "antigravity adapter ~/.gemini/config/skills/sdd-$ROLE missing — run scripts/build-adapters.sh" >&2; exit 4; } ;;
esac

# --- resolve the working root (and worktree, for implement) -------------------

ROOT="$PROJ_ROOT"
LIVE_SPEC="$SPEC_DIR"
EXTRA_DIRS=()   # dirs the run must WRITE beyond its working root
READ_DIRS=()    # read-only context (claude/copilot/antigravity --add-dir; codex reads freely)

if (( UMBRELLA )) && [[ "$ROLE" != "implement" ]]; then
  # Hub-rooted phases: the hub owns every artifact these phases write
  # (the spec dir, briefs/, knowledge/); declared repos are read-only context.
  ROOT="$HUB_DIR"
  for r in $DECLARED_REPOS; do
    if p="$("$SYSMAP" path "$r" 2>/dev/null)"; then
      READ_DIRS+=("$p")
    else
      echo "warning: declared repo '$r' not resolvable on this machine — the run explores what it can reach" >&2
    fi
  done
fi

if [[ "$ROLE" == "implement" ]]; then
  if (( UMBRELLA )); then
    REPO_PATH="$("$SYSMAP" path "$REPO_NAME")" \
      || { echo "cannot resolve repo '$REPO_NAME' (system-map.sh path) — register it on this machine first" >&2; exit 4; }
    if (( DRY )); then
      WT="<worktree — spec-worktree.sh --repo $REPO_NAME would cut/reuse it here>"
    else
      WT="$("$WORKTREE_SH" --repo "$REPO_NAME" "$SPEC_DIR" | tail -1)" \
        || { echo "spec-worktree.sh --repo $REPO_NAME failed — cannot dispatch implement" >&2; exit 4; }
    fi
    if [[ -d "$WT" ]]; then
      # Worktree guard before handing the tree to a foreign agent.
      branch="$(git -C "$WT" rev-parse --abbrev-ref HEAD 2>/dev/null)"
      [[ "$branch" == "spec/$SLUG" ]] || { echo "worktree guard failed: $WT is on '$branch', expected spec/$SLUG" >&2; exit 4; }
    fi
    # LIVE_SPEC stays the hub spec dir — umbrella artifacts never live in a repo.
    ROOT="$WT"
    EXTRA_DIRS+=("$REPO_PATH")   # worktree git ops write into the main repo's .git
    EXTRA_DIRS+=("$HUB_DIR")     # tasks.md/STATUS.md/notes/ live in the hub spec dir
  else
    WT="$(fm_get "$SPEC_DIR/STATUS.md" worktree 2>/dev/null)"
    if [[ -z "$WT" || "$WT" == "none" || ! -d "$WT" ]]; then
      if (( DRY )); then
        WT="<worktree — spec-worktree.sh would cut/reuse it here>"
      else
        WT="$("$WORKTREE_SH" "$SPEC_DIR" | tail -1)" || { echo "spec-worktree.sh failed — cannot dispatch implement" >&2; exit 4; }
      fi
    fi
    if [[ -d "$WT" ]]; then
      # Worktree guard before handing the tree to a foreign agent.
      branch="$(git -C "$WT" rev-parse --abbrev-ref HEAD 2>/dev/null)"
      [[ "$branch" == "spec/$SLUG" ]] || { echo "worktree guard failed: $WT is on '$branch', expected spec/$SLUG" >&2; exit 4; }
      LIVE_SPEC="$WT/.specify/specs/$SLUG"
      [[ -d "$LIVE_SPEC" ]] || { echo "live spec dir missing in worktree: $LIVE_SPEC (commit the spec docs on the base branch first)" >&2; exit 4; }
    else
      LIVE_SPEC="$WT/.specify/specs/$SLUG"   # dry-run placeholder path
    fi
    ROOT="$WT"
    EXTRA_DIRS+=("$PROJ_ROOT")   # worktree git ops write into the main repo's .git
  fi
fi
if [[ "$ROLE" == "retro" && "$ROOT" != "$HUB_DIR" ]]; then
  EXTRA_DIRS+=("$HUB_DIR")     # retro files lessons into hub knowledge/ + briefs/
fi

# --- capture file + prompt -----------------------------------------------------

TS="$(date +%Y%m%d-%H%M%S)"
dispatch_dir="$LIVE_SPEC/notes/verification/dispatch"
CAP="$dispatch_dir/$ROLE-$TS.XXXXXX"

task_line=""
if [[ "$ROLE" == "implement" ]]; then
  if (( UMBRELLA )); then
    if [[ -n "$TASK" ]]; then task_line="Execute exactly task $TASK (it must be tagged [repo:$REPO_NAME] — if it isn't, stop and report), then stop."
    elif [[ -n "$STAGE" ]]; then task_line="Execute ALL remaining tasks in stage '$STAGE' tagged [repo:$REPO_NAME] in dependency order (then stop before the next stage)."
    elif (( ALL )); then task_line="Execute ALL remaining tasks tagged [repo:$REPO_NAME] in dependency order, then stop."
    else task_line="Execute the next pending task tagged [repo:$REPO_NAME], then stop."
    fi
  else
    if [[ -n "$TASK" ]]; then task_line="Execute exactly task $TASK, then stop."
    elif [[ -n "$STAGE" ]]; then task_line="Execute ALL remaining tasks in stage '$STAGE' in dependency order (then stop before the next stage)."
    elif (( ALL )); then task_line="Execute ALL remaining tasks in dependency order (orchestrated mode), then stop."
    else task_line="Execute the next pending task, then stop."
    fi
  fi
fi

wt_line=""
if [[ "$ROLE" == "implement" ]]; then
  if (( UMBRELLA )); then
    wt_line="The [repo:$REPO_NAME] worktree is already cut: your working directory IS that worktree (branch spec/$SLUG). Run the worktree guard, skip re-cutting, and keep all code edits under it.
"
  else
    wt_line="The spec worktree is already cut: your working directory IS the worktree (branch spec/$SLUG). Run the worktree guard, skip re-cutting, and work only under it.
"
  fi
fi

umb_line=""
if (( UMBRELLA )); then
  if [[ "$ROLE" == "implement" ]]; then
    umb_line="UMBRELLA SPEC — $SLUG spans repos: $DECLARED_REPOS. This run owns ONLY the [repo:$REPO_NAME] slice:
- The hub spec dir ($LIVE_SPEC) owns tasks.md/STATUS.md/notes/ — edit the artifacts there; never commit in the hub.
- Code edits and commits happen ONLY in your working directory (the $REPO_NAME worktree).
- Never execute gate tasks (an *Agent:* line / Reality Check stage) or Ship tasks — they are spec-wide and stay interactive.
- A task whose dependencies land in another repo and are not [x] yet: skip it and report it as blocked.
- Update the STATUS.md Repo matrix row for $REPO_NAME (branch/worktree/tasks done) as tasks land.
"
  else
    umb_line="UMBRELLA SPEC — $SLUG spans repos: $DECLARED_REPOS. Your working directory is the hub, which owns all spec artifacts; read ~/.sdd/templates/umbrella-guide.md and follow its section for this phase. Declared repo checkouts are read-only context — resolve their paths with ~/.sdd/scripts/system-map.sh path <name>.
"
  fi
fi

RUN_DATE="$(date +%Y-%m-%d)"
RUN_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
VPOLICY=""
vspec="$LIVE_SPEC"
[[ -d "$vspec" ]] || vspec="$SPEC_DIR"
if [[ -d "$vspec" && -x "$HUB_DIR/scripts/spec-gate.sh" ]]; then
  VPOLICY="$("$HUB_DIR/scripts/spec-gate.sh" mode "$vspec" 2>/dev/null || true)"
fi

# make_prompt <cli> — the run's prompt for the CLI an attempt runs on. Built
# per attempt: a usage-limit fallback was handed the first CLI's skill pointer
# and told to record that CLI as active_tool.
make_prompt() {
  local pointer signals rem_budget="" spent=0
  case "$1" in
    codex)   pointer="Your instructions are your installed skill: read $CODEX_DIR/skills/sdd-$ROLE/SKILL.md and execute it for that spec directory." ;;
    copilot) pointer="You are the sdd-$ROLE agent — your agent instructions ARE the phase skill; execute them for that spec directory." ;;
    claude)  pointer="Invoke your sdd-$ROLE skill (the /sdd:$ROLE phase) for that spec directory."
      # --model/--effort below already pin this run (full model id): the skill's phase agent would only re-pin it to an alias.
      case "$ROLE" in plan|tasks) pointer="$pointer You are the $ROLE phase agent: the dispatcher started this session on the phase's model policy." ;; esac ;;
    antigravity) pointer="Your instructions are your installed skill: read $HOME/.gemini/config/skills/sdd-$ROLE/SKILL.md (and the canonical hub skill it points to, ~/.sdd/skills/sdd-$ROLE/SKILL.md, in full) and execute it for that spec directory." ;;
  esac
  if [[ -n "$TIME_BUDGET" ]]; then
    if [[ -n "${started:-}" ]]; then
      spent=$(( $(date +%s) - started ))
      (( spent < 0 )) && spent=0
      rem_budget=$(( TIME_BUDGET - spent ))
      (( rem_budget < 0 )) && rem_budget=0
    else
      rem_budget="$TIME_BUDGET"
    fi
  fi
  signals="Resource signals:
- Date: $RUN_DATE (started $RUN_UTC)"
  [[ -n "$VPOLICY" ]] && signals="$signals
- Verification policy: $VPOLICY"
  [[ -n "$rem_budget" ]] && signals="$signals
- Time budget: ${rem_budget}s remaining — pace work, parallelize independent steps, and stop cleanly before running out of time."
  signals="$signals
- Environment/harness friction: if you hit a broken tool, missing file, bad credential, or silent tool failure, record it (never paste secrets or file contents) with: bash ~/.sdd/scripts/spec-report.sh add \"$LIVE_SPEC\" --kind <env|tool|task|harness|credential|flaky> --summary \"<what broke>\""

  PROMPT="NON-INTERACTIVE DISPATCHED RUN — sent from another CLI via ~/.sdd/scripts/spec-dispatch.sh.
Execute the SDD $ROLE phase for the spec directory: $LIVE_SPEC
$pointer
$umb_line$wt_line$task_line

$signals

Rules for this run (they override any instruction to ask the user):
- Never ask the user anything. An unknown you cannot resolve from the artifacts or code -> write [NEEDS CLARIFICATION: <question>] in the artifact where the answer belongs, mirror it in STATUS.md Open questions, and stop cleanly.
- Follow the skill's grounding rules: evidence only from commands you actually ran; never fabricate.
- Update STATUS.md as the skill instructs, and set active_tool: $1.
- End with a short summary: what you produced, what remains, any [NEEDS CLARIFICATION] markers you left.${NOTE:+
- Extra context from the dispatcher: $NOTE}"
}

# --- build the target CLI's command -------------------------------------------

# build_command <cli> <codex-last-message-file>
# The aggregate capture is written by run_attempt below. Codex's native
# --output-last-message output therefore has its own sidecar rather than
# racing with tee over the aggregate capture.
build_command() {
  local attempt_cli="$1" last_message="$2" tier m e d
  make_prompt "$attempt_cli"
  CMD=("$attempt_cli")
  case "$attempt_cli" in
  codex)
    CMD=(codex exec)
    tier="$(policy get "$ROLE" codex tier 2>/dev/null)" || tier=""
    if [[ -n "$tier" && -f "$CODEX_DIR/sdd-$tier.config.toml" ]]; then
      CMD+=(--profile "sdd-$tier")
    else
      m="$(policy get "$ROLE" codex model 2>/dev/null)" || m=""
      [[ -n "$m" ]] && CMD+=(-m "$m")
    fi
    CMD+=(-C "$ROOT" -s workspace-write)
    # codex --add-dir grants WRITE; READ_DIRS stay off — workspace-write already reads the disk.
    for d in ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"}; do CMD+=(--add-dir "$d"); done
    CMD+=(--output-last-message "$last_message")
    CMD+=("$PROMPT")
    ;;
  copilot)
    CMD=(copilot --agent "sdd-$ROLE" -p "$PROMPT" -C "$ROOT" --allow-all-tools --no-color --log-level error)
    m="$(policy get "$ROLE" copilot model 2>/dev/null)" || m=""
    e="$(policy get "$ROLE" copilot effort 2>/dev/null)" || e=""
    [[ -n "$m" ]] && CMD+=(--model "$m")
    [[ -n "$e" ]] && CMD+=(--effort "$e")
    CMD+=(--add-dir "$HUB_DIR")
    for d in ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"} ${READ_DIRS[@]+"${READ_DIRS[@]}"}; do [[ "$d" == "$HUB_DIR" ]] || CMD+=(--add-dir "$d"); done
    ;;
  claude)
    CMD=(claude -p "$PROMPT" --dangerously-skip-permissions --output-format stream-json --verbose)
    m="$(policy get "$ROLE" claude model 2>/dev/null)" || m=""
    e="$(policy get "$ROLE" claude effort 2>/dev/null)" || e=""
    [[ -n "$m" ]] && CMD+=(--model "$m")
    [[ -n "$e" ]] && CMD+=(--effort "$e")
    CMD+=(--add-dir "$HUB_DIR")
    for d in ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"} ${READ_DIRS[@]+"${READ_DIRS[@]}"}; do [[ "$d" == "$HUB_DIR" ]] || CMD+=(--add-dir "$d"); done
    ;;
  antigravity)
    CMD=(agy -p "$PROMPT" --dangerously-skip-permissions)
    m="$(policy get "$ROLE" antigravity model 2>/dev/null)" || m=""
    e="$(policy get "$ROLE" antigravity effort 2>/dev/null)" || e=""
    [[ -n "$m" ]] && CMD+=(--model "$m")
    # agy rejects --effort when --model already carries an effort suffix
    # (e.g. gemini-4-neon-xhigh) or is a fixed-budget Orchestrator slug.
    if [[ -n "$e" ]]; then
      case "$m" in
        *-low|*-medium|*-high|*-xhigh|*-max|gemini-pro-orchestrator*) ;;
        *) CMD+=(--effort "$e") ;;
      esac
    fi
    CMD+=(--add-dir "$HUB_DIR")
    for d in ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"} ${READ_DIRS[@]+"${READ_DIRS[@]}"}; do [[ "$d" == "$HUB_DIR" ]] || CMD+=(--add-dir "$d"); done
    ;;
esac
}

build_command "$CLI" "$CAP.last-message"

if (( DRY )); then
  echo "dispatch:  $ROLE -> $CLI"
  (( UMBRELLA )) && echo "umbrella:  repos: $DECLARED_REPOS${REPO_NAME:+ — this run: [repo:$REPO_NAME] slice}"
  [[ -n "$STAGE" ]] && echo "stage:     $STAGE"
  [[ -n "$TIME_BUDGET" ]] && echo "budget:    ${TIME_BUDGET}s"
  echo "root:      $ROOT"
  echo "home:      $TARGET_HOME"
  echo "spec:      $LIVE_SPEC"
  echo "capture:   $CAP"
  echo "command:"
  printf '  %q' "${CMD[@]}"
  echo
  exit 0
fi

# --- run ------------------------------------------------------------------------

mkdir -p "$dispatch_dir" || exit 6
CAP="$(mktemp "$CAP")" || exit 6
trap 'rm -f "$CAP.last-message" "$CAP.classify" "$CAP.readiness" "$CAP.usage"' EXIT
bash "$STATUS_SH" set "$LIVE_SPEC" active_tool "$CLI" >/dev/null 2>&1 \
  || echo "  ${YELLOW}!${RESET} could not set active_tool in STATUS.md (continuing)" >&2

echo "dispatching $ROLE -> $CLI (root: $ROOT, home: $TARGET_HOME)" >&2
started=$(date +%s)
attempt_started="$started"
START_DAY="$(date +%Y-%m-%d)"

# claude_result <usage-file>
# `claude -p --output-format stream-json` prints one JSON message per line and a
# result message when each turn ends. Print the text the default format would
# have printed, so the capture and the usage-limit patterns read what they
# always did, and leave the run's token counts in <usage-file>. Each result's
# modelUsage is the running total, subagents included, so the last one counts
# (a crash can report zeros: those are skipped). A line that is not a JSON
# message passes through as it is. Other messages, and one cut off mid-write, are
# dropped: a tool's output in them could read as our own usage limit.
# shortcut: \uXXXX escapes are dropped from the text, upgrade when the CLI
# escapes printable characters that way (today: control and invisible ones).
claude_result() { # reads stdin
  USAGE_FILE="$1" LC_ALL=C awk '
    function text(s) {
      gsub(/\\n/, "\n", s); gsub(/\\t/, "\t", s); gsub(/\\[rbf]/, "", s)
      gsub(/\\u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]/, "", s)
      gsub(quote, "\"", s); gsub(slash, "\\", s)
      return s "\n"
    }
    BEGIN { slash = sprintf("%c", 1); quote = sprintf("%c", 2) }
    substr($0, 1, 2) != "{\"" { print; fflush(); next }
    !index($0, "\"type\":\"result\"") { next }
    {
      # Escaped backslashes and quotes become bytes JSON never holds raw. A split
      # on quotes then puts strings in the even parts, and the brackets and
      # numbers between them in the odd ones.
      line = $0; depth = 0; kind = said = models = ""; cost = "null"; split("", sum)
      gsub(/\\\\/, slash, line); gsub(/\\"/, quote, line)
      n = split(line, part, "\"")
      for (i = 1; i <= n; i++) {
        s = part[i]
        if (i % 2 == 0) {
          if (part[i + 1] ~ /^:/) {
            key[depth] = s
            if (depth == 2 && key[1] == "modelUsage") models = models (models == "" ? "" : " ") s
          } else if (depth == 1 && key[1] == "type") kind = s
          else if ((depth == 1 && key[1] == "result") || (depth == 2 && key[1] == "errors")) said = said text(s)
          continue
        }
        if (match(s, /^:[0-9][0-9.eE+-]*/)) {
          if (depth == 1 && key[1] == "total_cost_usd") cost = substr(s, 2, RLENGTH - 1)
          if (depth == 3 && key[1] == "modelUsage") sum[key[3]] += substr(s, 2, RLENGTH - 1)
        }
        gsub(/[^\[\]{}]/, "", s)
        for (j = 1; j <= length(s); j++) depth += index("[{", substr(s, j, 1)) ? 1 : -1
      }
      if (kind != "result") next
      if (turns++) print ""
      if (said == "") print
      else printf "%s", said
      fflush()
      if (sum["inputTokens"] + sum["outputTokens"] + sum["cacheReadInputTokens"] + sum["cacheCreationInputTokens"] == 0) next
      gsub(/[^ -~]/, "", models)   # the two stand-in bytes too, so the name stays valid JSON
      usage = sprintf("\"input_tokens\":%.0f,\"output_tokens\":%.0f,\"cache_read_tokens\":%.0f,\"cache_write_tokens\":%.0f,\"cost_usd\":%s,\"models_used\":\"%s\"", \
        sum["inputTokens"], sum["outputTokens"], sum["cacheReadInputTokens"], sum["cacheCreationInputTokens"], cost, models)
    }
    END { if (usage != "") print usage > ENVIRON["USAGE_FILE"] }
  '
}

# run_attempt <cli> <attempt-number>
# Every provider follows this pipe; Claude's stdout goes through claude_result
# first. `pipefail` preserves the provider's status when the rest succeeds. The
# offset isolates this attempt for classification.
run_attempt() {
  local attempt_cli="$1" attempt_number="$2" last_message attempt_rc=0
  attempt_started=$(date +%s)
  attempt_start=$(( $(wc -c < "$CAP") + 1 ))
  last_message="$CAP.last-message"
  build_command "$attempt_cli" "$last_message"
  { echo "# Dispatched $ROLE -> $attempt_cli (attempt $attempt_number) — $(date '+%Y-%m-%d %H:%M:%S')"; echo; } \
    | tee -a "$CAP" >/dev/null
  rm -f "$CAP.usage"
  if [[ "$attempt_cli" == claude ]]; then
    ( cd "$ROOT" && "${CMD[@]}" | claude_result "$CAP.usage" ) 2>&1 | tee -a "$CAP" || attempt_rc=$?
  else
    ( cd "$ROOT" && "${CMD[@]}" ) 2>&1 | tee -a "$CAP" || attempt_rc=$?
  fi
  if [[ -f "$last_message" ]]; then
    { echo; echo "# Provider final message"; cat "$last_message"; } | tee -a "$CAP" >/dev/null
    rm -f "$last_message"
  fi
  return "$attempt_rc"
}

attempted_cli() { # <cli> <attempted-cli...>
  local candidate="$1" attempted
  shift
  for attempted in "$@"; do
    [[ "$candidate" == "$attempted" ]] && return 0
  done
  return 1
}

# select_fallback <role> <attempted-cli...>
# The readiness probe's human reason is retained in the aggregate capture, but
# never written to an attempt slice: only provider output is classifier input.
select_fallback() {
  local fallback candidate readiness readiness_text
  fallback="$("$MP" limit fallback 2>/dev/null || true)"
  [[ -n "$fallback" ]] || return 1
  IFS=, read -r -a fallback_clis <<< "$fallback"
  for candidate in "${fallback_clis[@]}"; do
    if attempted_cli "$candidate" "$@"; then
      printf '# Fallback skipped: %s (already attempted)\n' "$candidate" | tee -a "$CAP" >/dev/null
      continue
    fi
    readiness="$CAP.readiness"
    if "$HUB_DIR/scripts/spec-dispatch-ready.sh" "$candidate" "$ROLE" >"$readiness" 2>&1; then
      printf '# Fallback selected: %s\n' "$candidate" | tee -a "$CAP" >/dev/null
      rm -f "$readiness"
      printf '%s\n' "$candidate"
      return 0
    fi
    readiness_text="$(tr '\n' ' ' < "$readiness")"
    readiness_text="${readiness_text% }"
    printf '# Fallback skipped: %s (%s)\n' "$candidate" "$readiness_text" | tee -a "$CAP" >/dev/null
    rm -f "$readiness"
  done
  return 1
}

park_classified() { # <kind> <reset>
  local park_kind="$1" park_reset="$2" backoff_minutes
  backoff_minutes="$("$MP" limit backoff_minutes 2>/dev/null || true)"
  [[ "$backoff_minutes" =~ ^[0-9]+$ ]] || backoff_minutes=60
  park_cmd=("$HUB_DIR/scripts/spec-resume.sh" park --spec "$LIVE_SPEC" --role "$ROLE" --kind "$park_kind")
  if [[ -n "$park_reset" ]]; then
    park_cmd+=(--reset "$park_reset")
  else
    park_cmd+=(--backoff-minutes "$backoff_minutes")
  fi
  park_cmd+=(-- "${ORIGINAL_ARGV[@]}")

  # spec-resume owns idempotency, reset/backoff jitter, scheduler registration,
  # STATUS events, and the nested retry cap. Do not recurse from this process.
  if ! (cd "$ORIGINAL_CWD" && "${park_cmd[@]}"); then
    echo "  ${RED}✗${RESET} could not park the classified dispatch — inspect $CAP" >&2
  fi
}

# record_telemetry <cli> <exit_code> <verified:true|false> <attempts>
# Appends one secret-free JSONL record under notes/verification/telemetry.jsonl
# (excluded from verification fingerprints). Token counts and cost are the ones
# the CLI reported (claude_result), else null — never estimated here.
record_telemetry() {
  local t_cli="$1" t_exit="$2" t_verified="$3" t_attempts="$4"
  local t_model t_effort t_scope t_elapsed t_bytes t_ts t_file t_usage
  t_model="$(policy get "$ROLE" "$t_cli" model 2>/dev/null || true)"
  t_effort="$(policy get "$ROLE" "$t_cli" effort 2>/dev/null || true)"
  if [[ -n "$TASK" ]]; then t_scope="task:$TASK"
  elif [[ -n "$STAGE" ]]; then t_scope="stage:$STAGE"
  elif (( ALL )); then t_scope="all"
  else t_scope="phase"
  fi
  t_elapsed=$(( $(date +%s) - ${attempt_started:-$started} ))
  (( t_elapsed < 0 )) && t_elapsed=0
  t_bytes=0
  [[ -f "$CAP" ]] && t_bytes="$(wc -c < "$CAP" | tr -d ' ')"
  t_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  t_usage="$(cat "$CAP.usage" 2>/dev/null)"
  [[ -n "$t_usage" ]] || t_usage='"input_tokens":null,"output_tokens":null,"cache_read_tokens":null,"cache_write_tokens":null,"cost_usd":null,"models_used":null'
  t_file="$LIVE_SPEC/notes/verification/telemetry.jsonl"
  mkdir -p "$LIVE_SPEC/notes/verification" 2>/dev/null || return 0
  T_TS="$t_ts" T_ROLE="$ROLE" T_CLI="$t_cli" T_MODEL="$t_model" T_EFFORT="$t_effort" \
  T_SCOPE="$t_scope" T_ATTEMPTS="$t_attempts" T_EXIT="$t_exit" T_VERIFIED="$t_verified" \
  T_ELAPSED="$t_elapsed" T_BYTES="$t_bytes" T_USAGE="$t_usage" \
  awk '
    function jesc(s,   out, i, c, n) {
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else if (c in ctrl) out = out ctrl[c]
        else out = out c
      }
      return out
    }
    BEGIN {
      for (i = 1; i < 32; i++) ctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
      ctrl["\b"] = "\\b"; ctrl["\f"] = "\\f"; ctrl["\n"] = "\\n"; ctrl["\r"] = "\\r"; ctrl["\t"] = "\\t"
      printf "{\"ts\":\"%s\",\"role\":\"%s\",\"cli\":\"%s\",\"model\":\"%s\",\"effort\":\"%s\",\"scope\":\"%s\",\"attempts\":%d,\"exit\":%d,\"verified\":%s,\"elapsed_s\":%d,\"output_bytes\":%d,%s}\n", \
        jesc(ENVIRON["T_TS"]), jesc(ENVIRON["T_ROLE"]), jesc(ENVIRON["T_CLI"]), \
        jesc(ENVIRON["T_MODEL"]), jesc(ENVIRON["T_EFFORT"]), jesc(ENVIRON["T_SCOPE"]), \
        ENVIRON["T_ATTEMPTS"] + 0, ENVIRON["T_EXIT"] + 0, ENVIRON["T_VERIFIED"], \
        ENVIRON["T_ELAPSED"] + 0, ENVIRON["T_BYTES"] + 0, ENVIRON["T_USAGE"]
    }
  ' >> "$t_file" 2>/dev/null || true
}

: > "$CAP"
rc=0
attempt_number=1
current_cli="$CLI"
attempted_clis=()
while :; do
  attempted_clis+=("$current_cli")
  rc=0
  run_attempt "$current_cli" "$attempt_number" || rc=$?
  (( rc == 0 )) && break

  attempt_cap="$CAP.classify"
  tail -c "+$attempt_start" "$CAP" > "$attempt_cap" || exit 6
  classification="$("$HUB_DIR/scripts/usage-limit.sh" classify "$current_cli" "$attempt_cap" 2>/dev/null || true)"
  rm -f "$attempt_cap"
  IFS=$'\t' read -r verdict kind reset _ <<< "$classification"
  if [[ "$verdict" != "limit" ]]; then
    echo >&2
    echo "elapsed: $(( $(date +%s) - started ))s — captured: $CAP" >&2
    echo "  ${RED}✗${RESET} $current_cli exited $rc — inspect $CAP; artifacts NOT verified" >&2
    record_telemetry "$current_cli" 6 false "$attempt_number"
    exit 6
  fi

  limit_present="$("$MP" limit present 2>/dev/null || true)"
  action=""
  if [[ "$limit_present" == "true" && "$kind" != "unknown" ]]; then
    action="$("$MP" limit "$kind" 2>/dev/null || true)"
  fi

  # No policy and explicit fail remain deliberately side-effect free. The
  # original argv/cwd snapshot is used below, rather than any parser state.
  if [[ "$limit_present" != "true" || "$kind" == "unknown" || "$action" == "fail" ]]; then
    echo >&2
    echo "elapsed: $(( $(date +%s) - started ))s — captured: $CAP" >&2
    echo "  ${YELLOW}!${RESET} provider usage limit: cli=$current_cli kind=$kind reset=${reset:-unknown} — artifacts NOT verified" >&2
    printf 'manual park: cd -- %q && ' "$ORIGINAL_CWD"
    manual_park=("$HUB_DIR/scripts/spec-resume.sh" park --spec "$LIVE_SPEC" --role "$ROLE" --kind "$kind")
    [[ -n "$reset" ]] && manual_park+=(--reset "$reset")
    manual_park+=(-- "${ORIGINAL_ARGV[@]}")
    printf '%q ' "${manual_park[@]}"
    printf '\n'
    for manual_cli in claude codex copilot antigravity; do
      [[ "$manual_cli" == "$current_cli" ]] && continue
      printf 'manual fallback (%s): ' "$manual_cli"
      printf '%q ' "${ORIGINAL_ARGV[@]}" --to "$manual_cli"
      printf '\n'
    done
    record_telemetry "$current_cli" 7 false "$attempt_number"
    exit 7
  fi

  if [[ "$action" == "park" ]]; then
    echo >&2
    echo "elapsed: $(( $(date +%s) - started ))s — captured: $CAP" >&2
    park_classified "$kind" "$reset"
    record_telemetry "$current_cli" 7 false "$attempt_number"
    exit 7
  fi

  if [[ "$action" == "delegate" ]] && (( attempt_number < 3 )); then
    next_cli="$(select_fallback "$ROLE" "${attempted_clis[@]}")" || next_cli=""
    if [[ -n "$next_cli" ]]; then
      "$STATUS_SH" append-decision "$LIVE_SPEC" \
        "delegated role=$ROLE kind=$kind from=$current_cli to=$next_cli reset=${reset:-unknown}" >/dev/null \
        || echo "  ${YELLOW}!${RESET} could not record provider failover in STATUS.md" >&2
      record_telemetry "$current_cli" 7 false "$attempt_number"
      current_cli="$next_cli"
      attempt_number=$((attempt_number + 1))
      continue
    fi
  fi

  # A delegate policy with no ready fallback (or after the third provider)
  # parks the original argv. This is intentionally a loop, not a re-exec.
  echo >&2
  echo "elapsed: $(( $(date +%s) - started ))s — captured: $CAP" >&2
  park_classified "$kind" "$reset"
  record_telemetry "$current_cli" 7 false "$attempt_number"
  exit 7
done

echo >&2
echo "elapsed: $(( $(date +%s) - started ))s — captured: $CAP" >&2

# --- verify the artifacts (deterministic, provider-agnostic) --------------------

verify_rc=0
case "$ROLE" in
  plan)
    upd="$(fm_get "$LIVE_SPEC/plan.md" updated 2>/dev/null)"
    # Either day: a run that crosses midnight stamps the plan with the day it
    # wrote it, which is no longer today.
    if [[ -n "$upd" && ( "$upd" == "$START_DAY" || "$upd" == "$(date +%Y-%m-%d)" ) ]]; then
      echo "  ${GREEN}✓${RESET} plan.md updated: $upd"
    else
      echo "  ${RED}✗${RESET} plan.md 'updated:' is '${upd:-unset}' (expected the day of this run) — the run may not have written the plan"
      verify_rc=1
    fi
    n=$(grep -c 'NEEDS CLARIFICATION' "$LIVE_SPEC/plan.md" 2>/dev/null || true)
    (( n > 0 )) && echo "  ${YELLOW}!${RESET} $n [NEEDS CLARIFICATION] marker(s) left in plan.md — resolve before /sdd:tasks"
    # A STATUS that predates the field carries none: legacy, not checked.
    review="$(fm_get "$LIVE_SPEC/STATUS.md" plan_review 2>/dev/null | awk '{print tolower($1)}')"
    case "$review" in
      ""|sound|waived) ;;
      *) echo "  ${RED}✗${RESET} plan review is '$review' — the plan is not cleared for /sdd:tasks (read notes/plan-review.md)"; verify_rc=1 ;;
    esac
    ;;
  tasks)
    bash "$HUB_DIR/scripts/sdd-analyze.sh" "$LIVE_SPEC" || verify_rc=1
    ;;
  implement)
    bash "$HUB_DIR/scripts/sdd-analyze.sh" "$LIVE_SPEC" || verify_rc=1
    bash "$HUB_DIR/scripts/spec-evidence.sh" "$LIVE_SPEC" || verify_rc=1
    ;;
  retro)
    if [[ -f "$LIVE_SPEC/notes/retro.md" ]]; then
      echo "  ${GREEN}✓${RESET} notes/retro.md written"
    else
      echo "  ${RED}✗${RESET} notes/retro.md missing — the run did not complete the retro"
      verify_rc=1
    fi
    ;;
esac

if (( verify_rc == 0 )); then
  record_telemetry "$current_cli" 0 true "$attempt_number"
  echo "  ${GREEN}✓${RESET} dispatch complete — read $CAP, then continue in your CLI (STATUS.md is current)"
  exit 0
fi
record_telemetry "$current_cli" 1 false "$attempt_number"
echo "  ${RED}✗${RESET} dispatched run finished but artifacts failed verification — read $CAP and the checker output above" >&2
exit 1
