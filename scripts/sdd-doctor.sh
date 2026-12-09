#!/usr/bin/env bash
# sdd-doctor.sh — validate a project's .specify/ layout.
#
# Checks:
#   - project path exists
#   - .specify/ exists (warning if not — pre-Phase-3 state)
#   - .specify/stack.yml exists and lists stacks
#   - .specify/constitution.md exists
#   - .specify/specs/ directory exists; each spec with tasks.md has a STATUS.md
#   - hub templates/, agents (opponent + reality-check), and scripts are present
#   - each declared stack has a matching overlay in hub
#   - model policy (models.yml): valid, build/ present + fresh, adapters stamped
#   - Codex/Copilot skill copies carry STATUS.md + worktree + opponent wiring
#   - repo briefs (briefs/<repo>.md): missing/stale counts via brief-status.sh
#
# Usage:
#   sdd-doctor.sh [<project-path>]    # defaults to cwd
#   sdd-doctor.sh --all               # iterate all projects in registry.yml
#   sdd-doctor.sh --hub-only           # hub + homes + adapters, no project
#   sdd-doctor.sh --help

set -uo pipefail

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"
. "$HUB_DIR/scripts/verification-lib.sh"
REGISTRY="$HUB_DIR/registry.yml"

init_colors

errors=0
warnings=0

usage() { usage_from_header "$0"; exit 0; }

pass()  { echo "  ${GREEN}✓${RESET} $1"; }
fail()  { echo "  ${RED}✗${RESET} $1"; errors=$((errors+1)); }
warn()  { echo "  ${YELLOW}!${RESET} $1"; warnings=$((warnings+1)); }
info()  { echo "  ${DIM}·${RESET} $1"; }

check_hub() {
  echo "Hub: $HUB_DIR"
  [[ -f "$HUB_DIR/constitution.md"            ]] && pass "constitution.md"           || fail "constitution.md missing"
  [[ -f "$HUB_DIR/registry.yml"               ]] && pass "registry.yml"              || fail "registry.yml missing"
  [[ -f "$HUB_DIR/templates/spec-template.md" ]] && pass "templates/spec-template.md"|| fail "spec template missing"
  [[ -f "$HUB_DIR/templates/plan-template.md" ]] && pass "templates/plan-template.md"|| fail "plan template missing"
  [[ -f "$HUB_DIR/templates/tasks-template.md" ]] && pass "templates/tasks-template.md"|| fail "tasks template missing"
  [[ -f "$HUB_DIR/templates/status-template.md" ]] && pass "templates/status-template.md"|| fail "status template missing"
  [[ -d "$HUB_DIR/templates/stack-overlays"   ]] && pass "templates/stack-overlays/" || fail "stack-overlays dir missing"
  [[ -f "$HUB_DIR/agents/opponent.agent.md"      ]] && pass "agents/opponent.agent.md"      || fail "opponent agent missing"
  [[ -f "$HUB_DIR/agents/reality-check.agent.md" ]] && pass "agents/reality-check.agent.md" || fail "reality-check agent missing"
  [[ -f "$HUB_DIR/skills/sdd-retro/SKILL.md"  ]] && pass "skills/sdd-retro (phase 5)"  || fail "sdd-retro skill missing"
  [[ -f "$HUB_DIR/skills/sdd-audit/SKILL.md"  ]] && pass "skills/sdd-audit (harness audit)" || fail "sdd-audit skill missing"
  [[ -x "$HUB_DIR/scripts/spec-worktree.sh"   ]] && pass "scripts/spec-worktree.sh"   || fail "spec-worktree.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/spec-pr.sh"         ]] && pass "scripts/spec-pr.sh"         || fail "spec-pr.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/sdd-analyze.sh"     ]] && pass "scripts/sdd-analyze.sh"     || fail "sdd-analyze.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/sdd-status.sh"      ]] && pass "scripts/sdd-status.sh"      || fail "sdd-status.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/spec-report.sh"     ]] && pass "scripts/spec-report.sh"     || fail "spec-report.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/sdd-audit.sh"       ]] && pass "scripts/sdd-audit.sh"       || fail "sdd-audit.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/sync.sh"            ]] && pass "scripts/sync.sh"            || fail "sync.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/system-map.sh"      ]] && pass "scripts/system-map.sh"      || fail "system-map.sh missing or not executable"
  [[ -x "$HUB_DIR/scripts/brief-status.sh"    ]] && pass "scripts/brief-status.sh"    || fail "brief-status.sh missing or not executable"
  # The scout's hook runs it through bash, so presence is what matters; without
  # it the hook is a no-op and "read-only" rests on the persona text alone.
  [[ -f "$HUB_DIR/templates/official-skills.md" ]] && pass "templates/official-skills.md (the official-skills table)" || fail "official-skills.md missing"
  [[ -f "$HUB_DIR/scripts/scout-guard.sh"     ]] && pass "scripts/scout-guard.sh (the read-only scout's Bash backstop)" || warn "scout-guard.sh missing — the scout's write guard is inert"
  # Every style guide an overlay names must exist: a dangling pointer sends an
  # implementer to read a file that is not there.
  local ov sg dangling=""
  for ov in "$HUB_DIR"/templates/stack-overlays/*.md; do
    [[ -f "$ov" ]] || continue
    sg="$(grep -oE 'templates/style-guides/[a-z0-9-]+\.md' "$ov" | head -1 || true)"
    [[ -z "$sg" || -f "$HUB_DIR/$sg" ]] || dangling="$dangling ${ov##*/}→${sg##*/}"
  done
  if [[ -z "$dangling" ]]; then
    pass "templates/style-guides/ (every guide an overlay names exists)"
  else
    fail "style guide named by an overlay is missing:$dangling"
  fi
  # specify, plan and tasks pick knowledge files by their Cue line: a file
  # without one is never opened, so the lesson in it is paid for again.
  local kf uncued=""
  for kf in "$HUB_DIR"/knowledge/*.md; do
    [[ -f "$kf" ]] || continue
    grep -q '^\*\*Cue:\*\*' "$kf" || uncued="$uncued ${kf##*/}"
  done
  if [[ -z "$uncued" ]]; then
    pass "knowledge/ (every file opens with a **Cue:** line)"
  else
    warn "knowledge file with no **Cue:** line — no phase will open it:$uncued"
  fi
  # Prerequisites the scripts shell out to. git is the floor for everything;
  # gh only for the PR half (spec-pr.sh, spec-ci.sh, /sdd:review).
  command -v git >/dev/null 2>&1 && pass "git on PATH" || fail "git not on PATH — worktrees, evidence capture and the gates all need it"
  command -v gh  >/dev/null 2>&1 && pass "gh on PATH"  || warn "gh not on PATH — spec-pr.sh / spec-ci.sh (/sdd:review) cannot open or watch PRs"
  # System map (multi-repo features) is optional; when present it must validate.
  if [[ -f "$HUB_DIR/system-map.yml" ]]; then
    if "$HUB_DIR/scripts/system-map.sh" check >/dev/null 2>&1; then
      pass "system-map.yml validates (system-map.sh check)"
    else
      fail "system-map.yml invalid — run scripts/system-map.sh check"
    fi
  else
    info "system-map.yml not present (multi-repo umbrella specs unavailable until created)"
  fi
  # Umbrella specs in the hub: each needs a STATUS.md like project specs do.
  if [[ -d "$HUB_DIR/specs" ]]; then
    local u_total=0 u_missing=0
    for sd in "$HUB_DIR"/specs/*/; do
      [[ -d "$sd" ]] || continue
      u_total=$((u_total+1))
      [[ -f "${sd}STATUS.md" ]] || { warn "umbrella spec $(basename "$sd") has no STATUS.md"; u_missing=$((u_missing+1)); }
    done
    (( u_total > 0 && u_missing == 0 )) && info "all $u_total umbrella spec(s) have STATUS.md"
  fi
  echo
}

# Model policy: models.yml -> stamped build/ copies -> homes + adapters.
check_model_policy() {
  echo "Model policy: models.yml → build/ + CLI adapters"
  if [[ ! -f "$HUB_DIR/models.yml" ]]; then
    info "models.yml not configured — every phase runs on the session model (scripts/configure-models.sh to tier them)"
    if [[ -d "$HUB_DIR/build" ]]; then
      warn "build/ exists without models.yml — run scripts/apply-models.sh (it will clean up), then sync.sh"
    fi
    echo
    return
  fi
  local policy_check
  if policy_check="$("$HUB_DIR/scripts/model-policy.sh" check 2>&1)"; then
    pass "models.yml valid"
    # A valid policy can still carry warnings (a role the kit added since this
    # models.yml was written keeps the session model) — surface, don't swallow.
    # Dispatch warnings are skipped: the dispatch block below reports those.
    local policy_line
    while IFS= read -r policy_line; do
      case "$policy_line" in
        "  ! dispatch:"*) ;;
        "  ! "*) warn "models.yml: ${policy_line#  ! }" ;;
      esac
    done <<<"$policy_check"
  else
    fail "models.yml invalid — run scripts/model-policy.sh check"
    # Keep the parser's on_limit-specific validation visible.  A generic
    # "models.yml invalid" is not actionable when the recovery policy is the
    # only malformed part of an otherwise usable policy.
    printf '%s\n' "$policy_check" | sed 's/^/    /'
  fi
  if [[ ! -f "$HUB_DIR/build/.stamp" ]]; then
    fail "build/ missing — run scripts/apply-models.sh then scripts/sync.sh (homes are serving un-stamped files)"
  else
    stale="$(find "$HUB_DIR/skills" "$HUB_DIR/agents" "$HUB_DIR/models.yml" -newer "$HUB_DIR/build/.stamp" 2>/dev/null | head -1)"
    if [[ -n "$stale" ]]; then
      warn "build/ is stale ($(basename "$stale") changed since last apply) — run scripts/apply-models.sh"
    else
      pass "build/ fresh (skills + agents stamped)"
    fi
  fi
  # Every codex home gets adapters: ~/.codex plus ~/.codex_* profile homes
  # (the CODEX_HOME=~/.codex_gym pattern) — check each one.
  local codex_home home_tag
  for codex_home in "$HOME/.codex" "$HOME"/.codex_*; do
    [[ -d "$codex_home" ]] || continue
    home_tag="${codex_home##*/}"
    if ls "$codex_home"/sdd-*.config.toml >/dev/null 2>&1; then
      local profiles="" pf
      for pf in "$codex_home"/sdd-*.config.toml; do
        profiles="$profiles${profiles:+, }$(basename "$pf" .config.toml)"
      done
      pass "$home_tag sdd-* profiles present ($profiles)"
    else
      warn "no sdd-* profiles in $home_tag — run scripts/build-adapters.sh"
    fi
    if [[ "$codex_home" != "$HOME/.codex" ]]; then
      [[ -f "$codex_home/skills/sdd-implement/SKILL.md" ]] \
        && pass "$home_tag sdd skills installed" \
        || warn "$home_tag has no sdd skills — run scripts/build-adapters.sh"
    fi
  done
  if [[ -d "$HOME/.copilot" ]] && "$HUB_DIR/scripts/model-policy.sh" get plan copilot model >/dev/null 2>&1; then
    if grep -q '^model:' "$HOME/.copilot/agents/sdd-plan.agent.md" 2>/dev/null; then
      pass "copilot adapters model-pinned"
    else
      warn "copilot adapters not model-pinned — run scripts/build-adapters.sh"
    fi
  fi
  # dispatch: — every mapped CLI must be runnable from here (binary + adapters).
  local drows
  drows="$("$HUB_DIR/scripts/model-policy.sh" dispatch 2>/dev/null)"
  if [[ -n "$drows" ]]; then
    [[ -x "$HUB_DIR/scripts/spec-dispatch.sh" ]] && pass "scripts/spec-dispatch.sh (dispatch map present)" \
      || fail "dispatch: map set but scripts/spec-dispatch.sh missing or not executable"
    while IFS=$'\t' read -r drole dcli; do
      [[ -n "$drole" ]] || continue
      if ! command -v "$(cli_bin "$dcli")" >/dev/null 2>&1; then
        warn "dispatch: $drole -> $dcli, but the $(cli_bin "$dcli") CLI is not on PATH"
        continue
      fi
      case "$dcli" in
        codex)       [[ -f "$HOME/.codex/skills/sdd-$drole/SKILL.md" ]] && pass "dispatch: $drole -> codex (adapter present)" \
                       || warn "dispatch: $drole -> codex but ~/.codex/skills/sdd-$drole missing — run scripts/build-adapters.sh" ;;
        copilot)     [[ -f "$HOME/.copilot/agents/sdd-$drole.agent.md" ]] && pass "dispatch: $drole -> copilot (agent present)" \
                       || warn "dispatch: $drole -> copilot but ~/.copilot/agents/sdd-$drole.agent.md missing — run scripts/build-adapters.sh" ;;
        antigravity) [[ -f "$HOME/.gemini/config/skills/sdd-$drole/SKILL.md" ]] && pass "dispatch: $drole -> antigravity (adapter present)" \
                       || warn "dispatch: $drole -> antigravity but ~/.gemini/config/skills/sdd-$drole missing — run scripts/build-adapters.sh" ;;
        claude)      pass "dispatch: $drole -> claude (skills symlinked via sync.sh)" ;;
      esac
    done <<<"$drows"
  fi

  # on_limit is global, but adapters are role-specific.  Check every configured
  # fallback against each dispatched role through the same conservative probe
  # used by spec-dispatch.sh; this never spends a provider turn to test auth.
  local limit_present fallback_csv fallback_cli fallback_role ready_output reason
  limit_present="$("$HUB_DIR/scripts/model-policy.sh" limit present 2>/dev/null || true)"
  if [[ "$limit_present" == "true" ]]; then
    pass "on_limit policy configured"
    fallback_csv="$("$HUB_DIR/scripts/model-policy.sh" limit fallback 2>/dev/null || true)"
    if [[ -z "$fallback_csv" ]]; then
      info "on_limit fallback list is empty — delegate will park when exhausted"
    elif [[ -z "$drows" ]]; then
      warn "on_limit fallbacks configured but no dispatch roles are mapped — adapter readiness cannot be checked"
    else
      while IFS= read -r fallback_role; do
        [[ -n "$fallback_role" ]] || continue
        IFS=, read -r -a fallback_clis <<<"$fallback_csv"
        for fallback_cli in "${fallback_clis[@]}"; do
          if ready_output="$("$HUB_DIR/scripts/spec-dispatch-ready.sh" "$fallback_cli" "$fallback_role" 2>&1)"; then
            pass "on_limit fallback: $fallback_cli ready for $fallback_role"
          else
            reason="$(printf '%s\n' "$ready_output" | head -1)"
            warn "on_limit fallback: $fallback_cli unavailable for $fallback_role — ${reason:-readiness probe failed}"
          fi
        done
      done < <(printf '%s\n' "$drows" | awk -F'\t' '{ print $1 }')
    fi
  fi
  echo
}

# Resume reconciliation intentionally lives outside check_model_policy():
# parked work must stay observable after models.yml is removed or never existed.
check_resume_reconciliation() {
  echo "Usage-limit recovery: parked resume units + scheduler"

  local resume="$HUB_DIR/scripts/spec-resume.sh"
  local scheduler="${SDD_RESUME_SCHEDULER:-$HUB_DIR/scripts/spec-resume-scheduler.sh}"
  local units jobs unit_id state run_at retry_count max_retries job_id
  local known_units="" pending_units=""

  if [[ ! -x "$resume" ]]; then
    fail "scripts/spec-resume.sh missing or not executable — cannot reconcile parked units"
    echo
    return
  fi
  if ! units="$("$resume" list --tsv 2>&1)"; then
    fail "could not list parked resume units"
    printf '%s\n' "$units" | sed 's/^/    /'
    echo
    return
  fi

  while IFS=$'\t' read -r unit_id state run_at retry_count max_retries _; do
    [[ -n "$unit_id" ]] || continue
    known_units="${known_units}${unit_id}"$'\n'
    case "$state" in
      pending)
        warn "resume: pending unit $unit_id (run_at=$run_at retries=$retry_count/$max_retries)"
        pending_units="${pending_units}${unit_id}"$'\n'
        ;;
      failed)
        warn "resume: failed unit $unit_id (retries=$retry_count/$max_retries)"
        ;;
    esac
  done <<<"$units"

  if [[ ! -x "$scheduler" ]]; then
    warn "resume scheduler is not executable: $scheduler — cannot check scheduler orphans"
    echo
    return
  fi
  if ! jobs="$($scheduler list 2>&1)"; then
    warn "could not list resume scheduler entries"
    printf '%s\n' "$jobs" | sed 's/^/    /'
    echo
    return
  fi

  # Pending units require a one-shot job. Failed units are deliberately kept
  # without jobs for diagnosis, so they are surfaced above but not orphaned.
  while IFS= read -r unit_id; do
    [[ -n "$unit_id" ]] || continue
    if ! printf '%s' "$jobs" | grep -Fqx -- "$unit_id"; then
      warn "resume orphan: pending unit $unit_id has no scheduler job"
    fi
  done <<<"$pending_units"

  while IFS= read -r job_id; do
    [[ -n "$job_id" ]] || continue
    if ! printf '%s' "$known_units" | grep -Fqx -- "$job_id"; then
      warn "resume orphan: scheduler job $job_id has no resume unit"
    fi
  done <<<"$jobs"
  echo
}

# Claude homes publish the hub via symlinks (skills/ + agents/); verify wiring.
check_claude_homes() {
  echo "Claude homes: ~/.claude* symlink wiring (via sync.sh --check)"
  if [[ ! -x "$HUB_DIR/scripts/sync.sh" ]]; then
    fail "sync.sh missing — cannot check home wiring"
    echo
    return
  fi
  local out
  if out="$("$HUB_DIR/scripts/sync.sh" --check 2>&1)"; then
    pass "every home symlinks skills/ + agents/ to the hub"
  else
    fail "home wiring broken — run scripts/sync.sh to repair"
    echo "$out" | grep -E '✗' | sed 's/^/    /'
  fi
  # Official skills (templates/official-skills.md; scripts/companions.sh is
  # the reader). ponytail v5 is part of how the kit works, so a home without
  # it is a warning; the stack-specific ones are information — a project may
  # not be on that stack. The kit's own rules still apply without any of them.
  if [[ -f "$HUB_DIR/scripts/companions.sh" ]]; then
    local c_home c_id c_level c_state c_install absent="" core_ok=1
    while IFS=$'\t' read -r _ c_home c_id c_level c_state _ c_install; do
      [[ -n "$c_id" && "$c_state" != installed ]] || continue
      if [[ "$c_level" == core ]]; then
        core_ok=0
        warn "$c_home: $c_id $c_state (the kit expects v5+) — $c_install"
      else
        case " $absent " in *" $c_id "*) ;; *) absent="$absent $c_id" ;; esac
      fi
    done < <(bash "$HUB_DIR/scripts/companions.sh" --tsv)
    (( core_ok )) && pass "ponytail v5+ in every CLI home"
    if [[ -n "$absent" ]]; then
      info "official skills missing from at least one home:$absent — scripts/companions.sh prints the install command per home"
    else
      pass "official skills installed in every CLI home (aws-core, stripe, nextjs, ui-ux-pro-max)"
    fi
  fi
  # ponytail injects into every subagent; the scout and gates never write code,
  # so scoping it to the implementers saves their tokens.
  local ph unscoped=""
  for ph in "$HOME/.claude" "$HOME"/.claude_*; do
    [[ -d "$ph/plugins/cache/ponytail" ]] || continue
    grep -qs 'PONYTAIL_SUBAGENT_MATCHER' "$ph/settings.json" || unscoped="$unscoped${unscoped:+, }${ph##*/}"
  done
  [[ -z "$unscoped" ]] || warn "ponytail injects into every subagent ($unscoped) — the scout and the gates pay for rules they never use; scope it to the implementers with PONYTAIL_SUBAGENT_MATCHER (docs: \"Ponytail\")"
  echo
}

# The Codex/Copilot skill copies diverge from the hub by necessity (single-agent
# vs subagent), so we can't line-diff them. Instead we check that each copy carries
# the load-bearing features the hub added: STATUS.md awareness, and (for implement)
# the worktree + opponent wiring. Drift here is a warning, not an error.
check_tool_adapters() {
  echo "Tool adapters: Codex + Copilot copies of the hub skills"
  local codex="$HOME/.codex/skills"
  local copilot="$HOME/.copilot/agents"
  local have_codex=0 have_copilot=0
  [[ -d "$HOME/.codex" ]] && have_codex=1
  [[ -d "$HOME/.copilot" ]] && have_copilot=1

  # Cursor takes one pointer skill per kit skill (build-adapters.sh);
  # Antigravity takes pointer skills plus 6 custom subagents under ~/.gemini/config/.
  local skill missing
  if [[ -d "$HOME/.cursor" ]]; then
    missing=0
    for skill in "$HUB_DIR"/skills/*/; do
      [[ -f "$HOME/.cursor/skills/$(basename "$skill")/SKILL.md" ]] || missing=$((missing+1))
    done
    (( missing == 0 )) && pass "cursor: every kit skill present" \
      || warn "cursor: $missing kit skill(s) missing — run scripts/build-adapters.sh"
  fi
  if [[ -d "$HOME/.gemini/config" ]]; then
    missing=0
    for skill in "$HUB_DIR"/skills/*/; do
      [[ -f "$HOME/.gemini/config/skills/$(basename "$skill")/SKILL.md" ]] || missing=$((missing+1))
    done
    (( missing == 0 )) && pass "antigravity: every kit skill present" \
      || warn "antigravity: $missing kit skill(s) missing — run scripts/build-adapters.sh"
    local ag_missing=0 ag_name
    for ag_name in sdd-opponent sdd-reality-check sdd-security-reviewer sdd-scout sdd-test-engineer sdd-implement-hard; do
      [[ -f "$HOME/.gemini/config/agents/$ag_name.md" ]] || ag_missing=$((ag_missing+1))
    done
    (( ag_missing == 0 )) && pass "antigravity: kit subagents present (6)" \
      || warn "antigravity: $ag_missing kit subagent(s) missing — run scripts/build-adapters.sh"
    if [[ -f "$HOME/.gemini/config/skills/sdd-implement/SKILL.md" ]]; then
      grep -q "Antigravity adaptation" "$HOME/.gemini/config/skills/sdd-implement/SKILL.md" \
        && pass "antigravity: delegation preamble wired" \
        || warn "antigravity: sdd-implement adapter stale — run scripts/build-adapters.sh"
    fi
  fi

  # No Codex/Copilot on this machine = nothing to check, not 14 warnings.
  # (build-adapters.sh likewise only generates adapters when the CLI dir exists.)
  if (( ! have_codex && ! have_copilot )); then
    info "neither ~/.codex nor ~/.copilot exists — their adapters are not applicable on this machine"
    echo
    return
  fi
  # Literal display text, not paths (SC2088 false positive).
  # shellcheck disable=SC2088
  (( have_codex ))   || info "~/.codex absent — skipping codex adapter checks"
  # shellcheck disable=SC2088
  (( have_copilot )) || info "~/.copilot absent — skipping copilot adapter checks"

  # adapter_file <tool> <phase> — echoes that tool's adapter path, or nothing
  # when the tool isn't installed here.
  adapter_file() {
    case "$1" in
      codex)   (( have_codex ))   && echo "$codex/sdd-$2/SKILL.md" ;;
      copilot) (( have_copilot )) && echo "$copilot/sdd-$2.agent.md" ;;
    esac
    return 0
  }

  local tool file
  for tool in codex copilot; do
    for phase in specify plan tasks implement; do
      file="$(adapter_file "$tool" "$phase")"
      [[ -z "$file" ]] && continue
      if [[ -f "$file" ]]; then
        grep -q "STATUS.md" "$file" && pass "$tool sdd-$phase: STATUS.md wired" || warn "$tool sdd-$phase: STATUS.md not wired"
      else
        warn "$tool sdd-$phase adapter not found (run scripts/build-adapters.sh)"
      fi
    done

    file="$(adapter_file "$tool" implement)"
    if [[ -n "$file" && -f "$file" ]]; then
      grep -q "spec-worktree" "$file" && pass "$tool implement: worktree wired" || warn "$tool implement: spec-worktree not wired"
      grep -q "opponent"      "$file" && pass "$tool implement: opponent wired" || warn "$tool implement: opponent gate not wired"
      grep -q "sdd-analyze"   "$file" && pass "$tool implement: analyze wired"  || warn "$tool implement: sdd-analyze not wired"
      grep -qi "retro"        "$file" && pass "$tool implement: retro wired"    || warn "$tool implement: retro not wired"
      grep -q "Legacy specs"  "$file" && pass "$tool implement: legacy-gate backfill wired" || warn "$tool implement: legacy-gate backfill not wired"
    fi

    file="$(adapter_file "$tool" tasks)"
    [[ -n "$file" && -f "$file" ]] && { grep -q "sdd-analyze" "$file" && pass "$tool tasks: analyze wired" || warn "$tool tasks: sdd-analyze not wired"; }

    file="$(adapter_file "$tool" plan)"
    [[ -n "$file" && -f "$file" ]] && { grep -q "MET-" "$file" && pass "$tool plan: MET wiring present" || warn "$tool plan: MET-### wiring missing"; }

    file="$(adapter_file "$tool" specify)"
    [[ -n "$file" && -f "$file" ]] && { grep -q "MET-" "$file" && pass "$tool specify: metrics question present" || warn "$tool specify: MET-### question missing"; }
  done

  if (( have_codex )); then
    [[ -f "$codex/sdd-retro/SKILL.md" ]] && pass "codex sdd-retro present" || warn "codex sdd-retro missing"
    [[ -f "$codex/sdd-review/SKILL.md" ]] && pass "codex sdd-review present" || warn "codex sdd-review missing (re-run build-adapters.sh)"
    [[ -f "$codex/sdd-audit/SKILL.md" ]] && pass "codex sdd-audit present" || warn "codex sdd-audit missing (re-run build-adapters.sh)"
  fi
  if (( have_copilot )); then
    [[ -f "$copilot/sdd-retro.agent.md" ]] && pass "copilot sdd-retro present" || warn "copilot sdd-retro missing"
    [[ -f "$copilot/sdd-review.agent.md" ]] && pass "copilot sdd-review present" || warn "copilot sdd-review missing (re-run build-adapters.sh)"
    [[ -f "$copilot/sdd-audit.agent.md" ]] && pass "copilot sdd-audit present" || warn "copilot sdd-audit missing (re-run build-adapters.sh)"
    [[ -f "$copilot/opponent.agent.md" ]] && pass "copilot opponent.agent.md present" || warn "copilot opponent.agent.md missing (Codex reads the hub path inline)"
  fi
  echo
}

# Repo briefs (briefs/<repo>.md): missing/stale detection via brief-status.sh.
check_briefs() {
  echo "Repo briefs: briefs/<repo>.md freshness (brief-status.sh)"
  if [[ ! -x "$HUB_DIR/scripts/brief-status.sh" ]]; then
    fail "brief-status.sh missing — cannot check briefs"
    echo
    return
  fi
  # A fresh install's map is the shipped example: its placeholder repos have
  # no briefs by construction, and /sdd:onboard has nothing real to research.
  if [[ -f "$HUB_DIR/system-map.yml" ]] && cmp -s "$HUB_DIR/system-map.yml" "$HUB_DIR/system-map.example.yml"; then
    info "system-map.yml is still the shipped example — describe your repos there, then run /sdd:onboard"
    echo
    return
  fi
  local tsv
  tsv="$("$HUB_DIR/scripts/brief-status.sh" list 2>/dev/null)"
  if [[ -z "$tsv" ]]; then
    info "no repos declared in system-map.yml — briefs not applicable"
    echo
    return
  fi
  local missing stale unknown extra
  missing=$(printf '%s\n' "$tsv" | awk -F'\t' '$5 == "missing"' | wc -l | tr -d ' ')
  stale=$(printf '%s\n' "$tsv" | awk -F'\t' '$5 == "stale"' | wc -l | tr -d ' ')
  unknown=$(printf '%s\n' "$tsv" | awk -F'\t' '$5 == "unknown"' | wc -l | tr -d ' ')
  extra=""; (( unknown > 0 )) && extra=", $unknown unknown"
  if (( missing == 0 && stale == 0 && unknown == 0 )); then
    pass "all repo briefs present and fresh"
  else
    warn "briefs: $missing missing, $stale stale$extra (run /sdd:onboard)"
  fi
  echo
}

check_project() {
  local proj="$1"
  echo "Project: $proj"
  if [[ ! -d "$proj" ]]; then
    fail "path does not exist"
    return
  fi
  pass "path exists"

  if [[ ! -d "$proj/.specify" ]]; then
    warn ".specify/ not yet created (Phase 3 work)"
    return
  fi
  pass ".specify/ exists"

  if [[ -f "$proj/.specify/stack.yml" ]]; then
    pass "stack.yml present"
    local vmode_default
    if vmode_default="$(vf_default_new_spec_mode "$proj" 2>&1)"; then
      info "default verification mode for new specs: $vmode_default"
    else
      fail "stack.yml verification policy invalid: $vmode_default"
    fi
    local stacks
    stacks=$(yml_list "$proj/.specify/stack.yml" stacks)
    if [[ -n "$stacks" ]]; then
      for s in $stacks; do
        if [[ -f "$HUB_DIR/templates/stack-overlays/$s.md" ]]; then
          pass "overlay for stack '$s'"
        else
          fail "no overlay for stack '$s'"
        fi
      done
    else
      warn "stack.yml has no parseable stacks: entry (inline [a, b] or block list)"
    fi
  else
    warn "stack.yml missing"
  fi

  [[ -f "$proj/.specify/constitution.md" ]] && pass "constitution.md" || warn "project constitution.md missing"

  # Optional project-level config. Both are committed files a teammate's
  # machine reads too, so a row that cannot take effect is said here.
  local line overlay_out
  if [[ -f "$proj/.specify/models.yml" ]]; then
    if [[ ! -f "$HUB_DIR/models.yml" ]]; then
      warn "models.yml overlay present, but this machine has no model policy — it is not applied (scripts/configure-models.sh)"
    elif overlay_out="$("$HUB_DIR/scripts/model-policy.sh" --project "$proj" check 2>&1)"; then
      pass "models.yml overlay valid (role/dispatch overrides for this project)"
      while IFS= read -r line; do
        case "$line" in "  ! project overlay"*) warn "models.yml overlay: ${line#  ! project overlay: }" ;; esac
      done <<<"$overlay_out"
    else
      fail "models.yml overlay invalid — run scripts/model-policy.sh --project $proj check"
      printf '%s\n' "$overlay_out" | grep -E 'project overlay|dispatch:' | sed 's/^/    /'
    fi
  fi
  if [[ -f "$proj/.specify/routing.md" ]]; then
    if overlay_out="$("$HUB_DIR/scripts/project-routing.sh" check "$proj" 2>&1)"; then
      pass "routing.md valid (every project skill and agent it names resolves)"
    else
      fail "routing.md invalid — run scripts/project-routing.sh check $proj"
      printf '%s\n' "$overlay_out" | sed 's/^/  /'
    fi
  fi
  if [[ -d "$proj/.specify/specs" ]]; then
    pass "specs/ directory"
    local missing=0 total=0
    for sd in "$proj"/.specify/specs/*/; do
      [[ -d "$sd" ]] || continue
      total=$((total+1))
      [[ -f "${sd}tasks.md" && ! -f "${sd}STATUS.md" ]] && { warn "no STATUS.md in $(basename "$sd")"; missing=$((missing+1)); }
      if [[ -f "${sd}spec.md" ]]; then
        local config_result config_rc=0 config_mode=tasks config_line config_error=0
        case "$(fm_get "${sd}STATUS.md" phase)" in specify|plan) config_mode=plan ;; esac
        config_result="$(vf_project_config "$sd" "$config_mode" "$proj/.specify/stack.yml" 2>&1)" || config_rc=$?
        while IFS= read -r config_line; do
          case "$config_line" in
            error:*) fail "${config_line#error: }"; config_error=1 ;;
            warning:*) warn "${config_line#warning: }" ;;
            ?*) fail "verification configuration parser: $config_line"; config_error=1 ;;
          esac
        done <<< "$config_result"
        if (( config_rc != 0 && config_error == 0 )); then
          fail "verification configuration parser failed with exit $config_rc"
        elif (( config_rc == 0 )) && [[ -z "$config_result" ]]; then
          pass "verification command configuration valid for $(basename "$sd")"
        fi
      fi
    done
    (( total > 0 && missing == 0 )) && info "all $total spec(s) have STATUS.md"
  else
    warn "specs/ directory missing"
  fi
  echo
}

# Through lib.sh's registry parser, like every other reader: quotes and inline
# comments stripped, a leading ~ expanded. A raw `path:` grep reported
# `"~/proj"  # mine` as a path that does not exist.
list_registry_paths() {
  local _name path _stacks
  while IFS=$'\t' read -r _name path _stacks; do
    expand_tilde "$path"
  done < <(registry_entries "$REGISTRY")
}

main() {
  local target="${1:-$PWD}"

  case "$target" in
    --help|-h) usage ;;
    --hub-only)
      check_hub
      check_model_policy
      check_resume_reconciliation
      check_claude_homes
      check_tool_adapters
      check_briefs
      ;;
    --all)
      check_hub
      check_model_policy
      check_resume_reconciliation
      check_claude_homes
      check_tool_adapters
      check_briefs
      if [[ ! -f "$REGISTRY" ]]; then
        fail "registry.yml missing at $REGISTRY"
        return
      fi
      while IFS= read -r p; do
        [[ -z "$p" ]] && continue
        check_project "$p"
      done < <(list_registry_paths)
      ;;
    *)
      check_hub
      check_model_policy
      check_resume_reconciliation
      check_claude_homes
      check_tool_adapters
      check_briefs
      check_project "$(cd "$target" 2>/dev/null && pwd || echo "$target")"
      ;;
  esac

  echo "---"
  if (( errors == 0 && warnings == 0 )); then
    echo "${GREEN}all green${RESET}"
    exit 0
  elif (( errors == 0 )); then
    echo "${YELLOW}$warnings warning(s)${RESET}, 0 errors"
    exit 0
  else
    echo "${RED}$errors error(s)${RESET}, $warnings warning(s)"
    exit 1
  fi
}

main "${1:-}"
