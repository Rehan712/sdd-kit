#!/usr/bin/env bash
# sdd-analyze.sh — cross-artifact consistency check for one spec directory.
#
# Deterministic lint of spec.md ↔ plan.md ↔ tasks.md before implementation:
#   - all four artifacts present (spec, plan, tasks, STATUS)
#   - no unresolved [NEEDS CLARIFICATION: …] markers in spec.md / plan.md
#   - every AC-### defined in spec.md is referenced by at least one
#     IMPLEMENTATION task (gate tasks enumerate every AC, so they don't count)
#   - every REQ-### is referenced by plan.md or tasks.md (warning)
#   - every AC/REQ id referenced in tasks.md actually exists in spec.md
#   - every task has an *Acceptance:* line; non-gate tasks have *Refs:*
#   - every non-gate, non-Ship task has a *Verify:* line — the exact runnable
#     command (or `manual: <what to observe>`) that proves it (warning)
#   - every [x] non-gate, non-Ship task has an *Evidence:* line (warning)
#   - the plan was reviewed before tasking (STATUS plan_review SOUND or
#     WAIVED; a STATUS that predates the field is not checked)
#   - no duplicate task ids
#   - the task graph is valid (spec-graph.sh check): every `Depends on:` names
#     a task, and no task waits on itself through a cycle
#   - both pre-ship gates present; their Agent: files exist on disk
#   - no template placeholders left over (<Spec Title>, T### skeletons, …)
#   - umbrella specs (repos: frontmatter): every non-gate/non-Ship task carries
#     a [repo:<name>] tag naming a declared repo; every declared repo has work
#   - [EXTERNAL: …] markers in spec.md are mirrored in STATUS.md (warning) —
#     unlike NEEDS CLARIFICATION they don't block; they're tracked blockers
#
# Run it: at the end of /sdd:tasks, in /sdd:implement pre-flight, or any time.
#
# Usage:
#   sdd-analyze.sh <spec-dir> [--phase plan|tasks]
#   sdd-analyze.sh --help
#
# Exit: 0 = clean (warnings allowed), 1 = errors found, 2 = usage.

set -uo pipefail

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"
. "$HUB_DIR/scripts/verification-lib.sh"

usage() { usage_from_header "$0"; exit 0; }

[[ "${1:-}" == "--help" || "${1:-}" == "-h" ]] && usage
SPEC_DIR="${1:-}"
[[ -z "$SPEC_DIR" || ! -d "$SPEC_DIR" ]] && { echo "usage: sdd-analyze.sh <spec-dir> [--phase plan|tasks]" >&2; exit 2; }
shift
phase_override=""
while (( $# )); do
  case "$1" in
    --phase)
      shift; phase_override="${1:-}"
      [[ "$phase_override" == plan || "$phase_override" == tasks ]] \
        || { echo "--phase must be plan or tasks" >&2; exit 2; }
      ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
SPEC_DIR="$(cd "$SPEC_DIR" && pwd)"

init_colors
errors=0; warnings=0
pass() { echo "  ${GREEN}✓${RESET} $1"; }
fail() { echo "  ${RED}✗${RESET} $1"; errors=$((errors+1)); }
warn() { echo "  ${YELLOW}!${RESET} $1"; warnings=$((warnings+1)); }

finish() {
  echo "---"
  if (( errors == 0 && warnings == 0 )); then
    echo "${GREEN}consistent${RESET} — spec/plan/tasks line up"
    exit 0
  elif (( errors == 0 )); then
    echo "${YELLOW}$warnings warning(s)${RESET}, 0 errors"
    exit 0
  else
    echo "${RED}$errors error(s)${RESET}, $warnings warning(s)"
    exit 1
  fi
}

check_bindings() { # <plan|tasks>
  local mode="$1" diag catalog rc=0 saw_error=0 line
  diag="$(mktemp "${TMPDIR:-/tmp}/sdd-analyze-bindings.XXXXXX" 2>/dev/null)" || {
    fail "cannot create verification binding diagnostics file"
    return
  }
  catalog="$(mktemp "${TMPDIR:-/tmp}/sdd-analyze-catalog.XXXXXX" 2>/dev/null)" || {
    rm -f "$diag"; fail "cannot create verification binding catalog file"; return
  }
  vf_bindings "$SPEC_DIR" "$mode" "" "$catalog" 2> "$diag" || rc=$?
  while IFS= read -r line; do
    case "$line" in
      error:*) saw_error=1; fail "verification contract: ${line#error: }" ;;
      warning:*) warn "verification contract: ${line#warning: }" ;;
      ?*) saw_error=1; fail "verification binding parser: $line" ;;
    esac
  done < "$diag"
  if (( rc != 0 && saw_error == 0 )); then
    fail "verification binding parser failed with exit $rc"
  elif (( rc == 0 )); then
    if [[ -n "$(fm_get "$spec" verification_contract)" ]]; then
      pass "verification contract bindings valid for $mode phase"
    else
      # In fast mode, validate authored FM/INV planning tables if present so
      # upfront planning rigor stays active without strict runtime ceremony.
      if vf_policy "$SPEC_DIR" >/dev/null 2>&1 && [[ "$VF_POLICY_MODE" == fast ]]; then
        local fdiag f_rc=0 f_saw=0
        fdiag="$(mktemp "${TMPDIR:-/tmp}/sdd-analyze-fastbind.XXXXXX" 2>/dev/null)" || fdiag=""
        if [[ -n "$fdiag" ]]; then
          vf_fast_bindings_check "$SPEC_DIR" "$mode" 2> "$fdiag" || f_rc=$?
          while IFS= read -r line; do
            case "$line" in
              error:*) f_saw=1; fail "verification bindings (fast): ${line#error: }" ;;
              warning:*) warn "verification bindings (fast): ${line#warning: }" ;;
              ?*) f_saw=1; fail "verification bindings (fast): $line" ;;
            esac
          done < "$fdiag"
          rm -f "$fdiag"
          if (( f_rc != 0 && f_saw == 0 )); then
            fail "fast verification binding check failed with exit $f_rc"
          elif (( f_rc == 0 )); then
            pass "fast verification mode bindings valid for $mode phase"
          fi
        else
          pass "legacy verification contract remains compatible"
        fi
      else
        pass "legacy verification contract remains compatible"
      fi
    fi
  fi
  rm -f "$diag" "$catalog"
}

spec="$SPEC_DIR/spec.md"; plan="$SPEC_DIR/plan.md"; tasks="$SPEC_DIR/tasks.md"; status="$SPEC_DIR/STATUS.md"

check_config() {
  local config_result rc=0 line saw_error=0
  config_result="$(vf_project_config "$SPEC_DIR" "$analysis_phase" "$SPEC_DIR/../../stack.yml" 2>&1)" || rc=$?
  while IFS= read -r line; do
    case "$line" in
      error:*) fail "${line#error: }"; saw_error=1 ;;
      warning:*) warn "${line#warning: }" ;;
      ?*) fail "verification configuration parser: $line"; saw_error=1 ;;
    esac
  done <<< "$config_result"
  if (( rc != 0 && saw_error == 0 )); then
    fail "verification configuration parser failed with exit $rc"
  elif (( rc == 0 )) && [[ -z "$config_result" ]]; then
    pass "verification command configuration valid"
  fi
}

if [[ -n "$phase_override" ]]; then
  analysis_phase="$phase_override"
else
  status_phase="$(fm_get "$status" phase)"
  case "$status_phase" in specify|plan) analysis_phase=plan ;; *) analysis_phase=tasks ;; esac
fi

echo "Analyzing: $SPEC_DIR"

# --- 1. artifacts present ---
required_artifacts=("$spec" "$plan")
[[ "$analysis_phase" == tasks ]] && required_artifacts+=("$tasks" "$status")
for f in "${required_artifacts[@]}"; do
  [[ -f "$f" ]] && pass "$(basename "$f") present" || fail "$(basename "$f") missing"
done
(( errors > 0 )) && { echo "---"; echo "${RED}$errors error(s)${RESET} — fix missing artifacts first"; exit 1; }

check_config

# --- 1b. unresolved clarification markers ---
# /sdd:specify and /sdd:plan write [NEEDS CLARIFICATION: …] instead of guessing.
# None may survive into tasking/implementation.
# The search's status is read: an absent marker is the passing result, so a
# search that failed must not read as one (O-017).
nc="$(grep -n '\[NEEDS CLARIFICATION' "$spec" "$plan")"; nc_rc=$?
if (( nc_rc > 1 )); then
  fail "spec.md and plan.md could not be searched for [NEEDS CLARIFICATION] markers (grep exit $nc_rc)"
elif [[ -n "$nc" ]]; then
  fail "unresolved [NEEDS CLARIFICATION] marker(s) — resolve before tasking/implementing:"$'\n'"$(printf '%s\n' "$nc" | head -5 | sed 's/^/      /')"
else
  pass "no unresolved [NEEDS CLARIFICATION] markers"
fi

# Plan mode deliberately stops before task IDs, future test files, gates and
# task ownership. It validates only the upstream definitions that tasking will
# consume. STATUS merely chooses the default mode; an explicit plan override
# does not require STATUS or tasks.md to exist.
if [[ "$analysis_phase" == plan ]]; then
  spec_acs=$(grep -oE 'AC-[0-9]{3}' "$spec" | sort -u)
  spec_reqs=$(grep -oE 'REQ-[0-9]{3}' "$spec" | sort -u)
  [[ -z "$spec_acs" ]] && fail "spec.md defines no AC-### ids" || pass "spec.md defines $(echo "$spec_acs" | wc -l | tr -d ' ') AC id(s)"
  [[ -z "$spec_reqs" ]] && warn "spec.md defines no REQ-### ids"
  unref=""
  for req in $spec_reqs; do
    grep -q "$req" "$plan" || unref="$unref $req"
  done
  [[ -n "$unref" ]] && warn "REQ(s) not referenced by plan.md:$unref"
  check_bindings plan
  leftovers=$(grep -nE '<(Title|Spec Title|One-line title|role|name|handle|slug)>|NNN-slug' "$spec" "$plan" 2>/dev/null | grep -v 'template' | head -5 || true)
  [[ -n "$leftovers" ]] && warn "template placeholders remain:"$'\n'"$(echo "$leftovers" | sed 's/^/      /')"
  finish
fi

# --- 1b2. plan review: a plan is reviewed once before it is tasked ---
# A STATUS written before the field existed carries none: legacy, not checked.
plan_review="$(fm_get "$status" plan_review | awk '{print tolower($1)}')"
case "$plan_review" in
  "") ;;
  sound|waived) pass "plan review: $plan_review" ;;
  *) fail "plan review is '$plan_review' — run the review step of /sdd:plan, or record the user's waiver: spec-status.sh set <spec-dir> plan_review WAIVED" ;;
esac

# --- 1c. external dependencies mirrored in STATUS ---
# [EXTERNAL: <team/repo> — <what> — needed-by <date>] marks a dependency on a
# repo we don't own. It doesn't block (we stub at the contract), but it must be
# visible in STATUS.md blockers so no session ships forgetting it.
while IFS= read -r ext; do
  [[ -z "$ext" ]] && continue
  # Key = the <team/repo> part: everything before the first space-delimited dash.
  key="$(printf '%s' "$ext" | sed -E 's/^\[EXTERNAL:[[:space:]]*//; s/[[:space:]]+(—|--|-)[[:space:]].*$//; s/\][[:space:]]*$//')"
  if [[ -n "$key" ]] && ! grep -qF "$key" "$status"; then
    warn "external dependency '$key' not mirrored in STATUS.md blockers"
  fi
done < <(grep -o '\[EXTERNAL:[^]]*\]' "$spec" 2>/dev/null | sort -u || true)

# --- 2. id inventories ---
# Checked inventories: a short one hides an uncovered AC or a dangling ref.
spec_acs="$(vf_ids 'AC-[0-9]{3}' "$spec")" || fail "spec.md could not be read for its AC ids"
spec_reqs=$(grep -oE 'REQ-[0-9]{3}' "$spec" | sort -u)
task_refs="$(vf_ids '(AC|REQ)-[0-9]{3}' "$tasks")" || fail "tasks.md could not be read for its AC and REQ references"

[[ -z "$spec_acs" ]] && fail "spec.md defines no AC-### ids" || pass "spec.md defines $(echo "$spec_acs" | wc -l | tr -d ' ') AC id(s)"
[[ -z "$spec_reqs" ]] && warn "spec.md defines no REQ-### ids"

# --- 3. AC coverage: every spec AC referenced by an IMPLEMENTATION task ---
# The two gate tasks enumerate every AC by design, so counting their Refs would
# make this check vacuously green. A task is a gate iff its block carries an
# *Agent:* line; coverage counts the other tasks only.
impl_refs=$(awk "$_VF_AWK_TEXT"'
  function flush() { if (id != "" && !gate) print buf; id=""; buf=""; gate=0 }
  vf_quoted($0) { next }
  /^- \[[ xX~]\] \*\*T[0-9]{3}[a-z0-9]*\*\*/ { flush(); match($0, /T[0-9]{3}[a-z0-9]*/); id = substr($0, RSTART, RLENGTH) }
  /^##[^#]/ { flush() }
  /\*Agent:\*/ { gate=1 }
  { if (id != "") buf = buf " " $0 }
  END { flush() }
' "$tasks" | grep -oE '(AC|REQ)-[0-9]{3}' | sort -u)
uncovered=""
for ac in $spec_acs; do
  grep -q "^$ac$" <<< "$impl_refs" || uncovered="$uncovered $ac"
done
if [[ -n "$uncovered" ]]; then
  fail "AC(s) not covered by any implementation task (gate Refs don't count):$uncovered"
else
  [[ -n "$spec_acs" ]] && pass "every AC is covered by an implementation task"
fi

# --- 4. REQ coverage (warning): every REQ referenced by plan or tasks ---
unref=""
for req in $spec_reqs; do
  { grep -q "$req" "$plan" || grep -q "$req" "$tasks"; } || unref="$unref $req"
done
[[ -n "$unref" ]] && warn "REQ(s) not referenced by plan.md or tasks.md:$unref"

# --- 5. dangling refs: ids used in tasks.md that spec.md never defined ---
dangling=""
for id in $task_refs; do
  grep -q "$id" "$spec" || dangling="$dangling $id"
done
[[ -n "$dangling" ]] && fail "tasks.md references id(s) missing from spec.md:$dangling" || pass "all task refs resolve to spec ids"

# --- 5b. umbrella specs: [repo:<name>] tags ---
# An umbrella spec (repos: frontmatter) spans repos; every implementation task
# must say which repo it lands in, and every tag must name a declared repo.
declared_repos="$(spec_declared_repos "$SPEC_DIR")"
task_map="$(awk "$_VF_AWK_TEXT"'
  vf_quoted($0) { next }
  /^##[^#]/ { stage=vf_heading_text(vf_original) }
  /^- \[[ xX~]\] \*\*T[0-9]{3}[a-z0-9]*\*\*/ {
    match($0, /T[0-9]{3}[a-z0-9]*/); id=substr($0,RSTART,RLENGTH)
    tag=""
    if (match($0, /\[repo:[^]]+\]/)) tag=substr($0,RSTART+6,RLENGTH-7)
    print id "\t" stage "\t" tag
  }
' "$tasks")"
if [[ -n "$declared_repos" ]]; then
  untagged=""; badtag=""
  while IFS=$'\t' read -r tid tstage ttag; do
    [[ -z "$tid" ]] && continue
    [[ "$tstage" =~ Reality|Ship ]] && continue
    if [[ -z "$ttag" ]]; then
      untagged="$untagged $tid"
    elif ! list_has "$declared_repos" "$ttag"; then
      badtag="$badtag ${tid}[repo:$ttag]"
    fi
  done <<< "$task_map"
  [[ -n "$untagged" ]] && fail "umbrella spec: task(s) missing a [repo:<name>] tag:$untagged"
  [[ -n "$badtag" ]] && fail "umbrella spec: task(s) tagged with undeclared repo(s):$badtag"
  [[ -z "$untagged$badtag" ]] && pass "every implementation task carries a declared [repo:] tag"
  for r in $declared_repos; do
    grep -q "\[repo:$r\]" "$tasks" || warn "declared repo '$r' has no tasks — drop it from repos: or task it"
  done
else
  stray="$(grep -oE '\[repo:[^]]+\]' "$tasks" | sort -u | paste -sd' ' - || true)"
  [[ -n "$stray" ]] && warn "[repo:] tags present but spec.md declares no repos: frontmatter — tags are ignored:$stray"
fi

# --- 6. per-task structure: Acceptance on every task, Refs outside gate/setup/ship ---
# Accepted "acceptance" labels: *Acceptance:*, *Acceptance (anything):*, *Done:*
# (the o-task convention pairs *Defect:* with *Done:*).
# Also emits one AGENTLINE record per task carrying an *Agent:* line, so gate
# validation below sees the whole task block — not a fixed grep window.
tmp="$(mktemp "${TMPDIR:-/tmp}/sdd-analyze.XXXXXX" 2>/dev/null)" \
  || { echo "  ${RED}✗${RESET} cannot create a temp file under ${TMPDIR:-/tmp}"; exit 1; }
trap 'rm -f "$tmp"' EXIT
awk -v RED="$RED" -v YELLOW="$YELLOW" -v RESET="$RESET" "$_VF_AWK_TEXT"'
  function verify_command(s, rest,close_pos) {
    sub(/^.*\*Verify:\*[[:space:]]*/,"",s)
    if (substr(s,1,1)!="`") return ""
    rest=substr(s,2); close_pos=index(rest,"`")
    if (close_pos<=1) return ""
    return substr(rest,1,close_pos-1)
  }
  function weak_verify(command, low) {
    low=tolower(command)
    # shortcut: handle unquoted file/FD redirects and direct runners; use Verify kind for quoting, heredocs or wrappers.
    gsub(/(^|[[:space:]])[0-9]+([<>]&|<>|>>|>\||[<>])[[:space:]]*[^[:space:]<>&|;()"\\\047]+/, " ", low)
    gsub(/([<>]&|&>|<>|>>|>\||[<>])[[:space:]]*[^[:space:]<>&|;()"\\\047]+/, " ", low)
    sub(/^[[:space:]]+/, "", low)
    # A known tool keeps its meaning under a test-looking executable path.
    if (low ~ /^([^[:space:]<>&|;()]*\/)?(tsc|npm|pnpm|yarn|bun|go|make|cargo|test)([[:space:]<>&|;()]|$)/)
      sub(/^[^[:space:]<>&|;()]*\//, "", low)
    if (low ~ /^([^[:space:]<>&|;()]*\/)?(grep|rg|diff)([[:space:]<>&|;()]|$)/) return 1
    if (low ~ /^(([^[:space:]<>&|;()]*\/)?(bash|sh|zsh)[[:space:]]+(-[euxv]+[[:space:]]+)*)?([^[:space:]<>&|;()]*\/)?tests?[\/.:_-][^[:space:]<>&|;()]*([[:space:]<>&|;()]|$)/ ||
        low ~ /^([^[:space:]<>&|;()]*\/)?(node[[:space:]]+--test|cargo[[:space:]]+test|(python[23]?[[:space:]]+-m[[:space:]]+)?pytest|bats)([[:space:]<>&|;()]|$)/ ||
        low ~ /^([^[:space:]<>&|;()]*\/)?((npm|pnpm|yarn)[[:space:]]+(run[[:space:]]+)?test|(bun|go|make)[[:space:]]+test)([[:space:]<>&|;()]|$)/) return 0
    return low ~ /typecheck|^tsc[[:space:]]+([^[:space:]]+[[:space:]]+)*--noemit|(^|[[:space:]])[^[:space:]]*build([[:space:]<>&|;()]|$)|test[[:space:]]+-[ef][[:space:]]/
  }
  function flush() {
    if (id == "") return
    if (!has_acc) {
      if (oos) { printf "  %s!%s task %s (marked out-of-scope) has no acceptance line\n", YELLOW, RESET, id; warns++ }
      else     { printf "  %s✗%s task %s has no *Acceptance:* (or *Done:*) line\n", RED, RESET, id; errs++ }
    }
    if (!has_refs && stage != "Setup" && stage != "Ship" && stage !~ /Reality/) {
      printf "  %s!%s task %s has no *Refs:* line (stage: %s)\n", YELLOW, RESET, id, stage; warns++
    }
    if (!has_ver && !is_gate && !oos && stage != "Ship") {
      printf "  %s!%s task %s has no *Verify:* line (exact command, or manual: <what to observe>)\n", YELLOW, RESET, id; warns++
    }
    if (has_ver && !has_kind && refs_text ~ /AC-[0-9][0-9][0-9]/ && weak_verify(verify_command(verify_text))) {
      printf "  %s!%s task %s has an untyped AC Verify that offers only build/typecheck/text-presence evidence\n", YELLOW, RESET, id; warns++
    }
    if (is_done && !has_ev && !is_gate && stage != "Ship") {
      printf "  %s!%s task %s is [x] but has no *Evidence:* line — a ticked box without evidence is an unproven claim\n", YELLOW, RESET, id; warns++
    }
    id = ""
  }
  vf_quoted($0) { next }
  /^##[^#]/ { flush(); stage=vf_heading_text(vf_original) }
  /^- \[[ xX~]\] \*\*T[0-9]{3}[a-z0-9]*\*\*/ {
    flush()
    match($0, /T[0-9]{3}[a-z0-9]*/); id = substr($0, RSTART, RLENGTH)
    subj = $0
    has_acc=0; has_refs=0; has_ev=0; has_ver=0; has_kind=0; is_gate=0
    refs_text=""; verify_text=""
    is_done = ($0 ~ /^- \[[xX]\]/) ? 1 : 0
    oos = ($0 ~ /OUT OF .*SCOPE/) ? 1 : 0
    if (seen[id]++) { printf "  %s✗%s duplicate task id %s\n", RED, RESET, id; errs++ }
    next
  }
  /\*Acceptance[^*]*:\*/ || /\*Done:\*/ { has_acc=1 }
  /\*Refs:\*/ { has_refs=1; refs_text=$0 }
  /\*Verify kind:\*/ { has_kind=1 }
  /\*Verify:\*/ { has_ver=1; verify_text=$0 }
  /\*Evidence[^*]*:\*/ { has_ev=1 }
  /\*Agent:\*/ { is_gate=1; if (id != "") printf "AGENTLINE\t%s\t%s\t%s\n", id, subj, $0 }
  END {
    flush()
    printf "TASKCOUNTS %d %d %d\n", length(seen), errs, warns
  }
' "$tasks" > "$tmp" || true
task_summary=$(grep '^TASKCOUNTS' "$tmp" || true)
grep -v '^TASKCOUNTS\|^AGENTLINE' "$tmp" || true
# An empty summary means the awk pass itself failed — count it as an error
# instead of feeding empty vars into the arithmetic below.
[[ -z "$task_summary" ]] && fail "task analysis pass produced no summary (awk failed?)"
read -r _ tcount terrs twarns <<< "${task_summary:-TASKCOUNTS 0 0 0}"
errors=$((errors + terrs)); warnings=$((warnings + twarns))
(( tcount > 0 )) && pass "$tcount task(s) parsed" || fail "no tasks parsed from tasks.md"
(( tcount > 25 )) && warn "$tcount tasks — past the ~25 guideline; consider splitting the spec"

# --- 6b. versioned FM/INV/family/task bindings ---
check_bindings tasks

# --- 7. pre-ship gates present, Agent: files exist ---
# Project root = the ancestor holding .specify (spec dir is <root>/.specify/specs/NNN-slug).
proj_root="$(cd "$SPEC_DIR/../../.." && pwd)"
check_gate() {  # <label> <subject-or-path-regex>
  local label="$1" pat="$2" rec line agent_path
  rec=$(grep '^AGENTLINE' "$tmp" | grep -iE "$pat" | head -1 || true)
  if [[ -z "$rec" ]]; then
    fail "$label gate task not found (no task with an *Agent:* line matches /$pat/)"
    return
  fi
  line="${rec##*$'\t'}"
  # The path is the first .md token after the label; annotations (italic or plain
  # parentheticals, backticks) may surround it. The line was read through the
  # kernel's whitespace step, so any whitespace, a U+00A0 included, ends a token.
  agent_path=$(echo "$line" | sed -E 's/.*\*Agent:\*[[:space:]]*//; s/`//g' | grep -oE '[^[:space:])(]+\.md' | head -1 || true)
  agent_path="${agent_path/#\~\//$HOME/}"   # [[ -f ]] doesn't expand ~
  if [[ -z "$agent_path" ]]; then
    if echo "$line" | grep -q '<'; then
      fail "$label gate Agent: still a template placeholder"
    else
      fail "$label gate Agent: line has no .md path: $line"
    fi
  else
    # Absolute (incl. ~-expanded) paths are checked as-is; relative paths
    # resolve against the PROJECT root — never the caller's cwd, which would
    # make the verdict depend on where the operator happens to stand.
    local resolved="$agent_path"
    [[ "$agent_path" != /* ]] && resolved="$proj_root/$agent_path"
    if [[ -f "$resolved" ]]; then
      pass "$label gate present, agent file exists"
    else
      fail "$label gate agent file not found: $agent_path"
    fi
  fi
}
check_gate "opponent" 'opponent'
check_gate "reality-check" 'reality.?check'
rm -f "$tmp"

# --- 7b. task graph: Depends-on refs resolve and nothing waits on itself ---
if graph="$(bash "$HUB_DIR/scripts/spec-graph.sh" check "$SPEC_DIR" 2>&1)"; then
  pass "task $graph"
else
  fail "task graph invalid (spec-graph.sh check):"$'\n'"$(echo "$graph" | sed 's/^/      /')"
fi

# --- 8. leftover template placeholders ---
leftovers=$(grep -nE '<(Title|Spec Title|One-line title|role|name|handle|slug)>|NNN-slug' "$spec" "$tasks" 2>/dev/null | grep -v 'template' | head -5 || true)
[[ -n "$leftovers" ]] && warn "template placeholders remain:"$'\n'"$(echo "$leftovers" | sed 's/^/      /')"

finish
