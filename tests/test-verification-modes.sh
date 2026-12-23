#!/usr/bin/env bash
# test-verification-modes.sh — configurable verification modes (fast, off, strict),
# policy precedence, fast Git-native floor/checkpoint caching, first-and-rc
# deferral, configurable round caps, and strict-mode snapshot performance fixes.

. "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

# Build a minimal fast-mode Git-backed spec with instrumented counters.
make_fast_git_spec() {
  local name="${1:-fastspec}" vmode="${2:-fast}" proj spec repo
  proj="$SANDBOX/$name"
  spec="$proj/.specify/specs/001-$name"
  mkdir -p "$spec/notes" "$proj/agents" "$proj/src" "$proj/tests"
  echo "opponent stub" > "$proj/agents/opponent.agent.md"
  echo "reality-check stub" > "$proj/agents/reality-check.agent.md"
  printf 'value=good\n' > "$proj/src/app.sh"
  cat > "$proj/tests/task-check.sh" <<EOF
#!/usr/bin/env bash
# AC-001
printf x >> "$SANDBOX/${name}-task-count"
. src/app.sh
[[ "\$value" == good ]] || exit 1
echo "task ok"
EOF
  cat > "$proj/tests/suite.sh" <<EOF
#!/usr/bin/env bash
# AC-001 AC-002
printf x >> "$SANDBOX/${name}-suite-count"
. src/app.sh
[[ "\$value" == good ]] || exit 1
echo "suite ok"
EOF
  cat > "$proj/tests/stage-check.sh" <<EOF
#!/usr/bin/env bash
printf x >> "$SANDBOX/${name}-stage-count"
echo "stage ok"
EOF
  chmod +x "$proj/tests/task-check.sh" "$proj/tests/suite.sh" "$proj/tests/stage-check.sh"
  cat > "$proj/.specify/stack.yml" <<EOF
stacks: []
gate_checks:
  - 'bash tests/suite.sh'
checkpoints:
  Backend:
    - 'bash tests/stage-check.sh'
EOF
  cat > "$spec/spec.md" <<EOF
---
spec_id: 001-$name
title: Fast mode fixture
status: accepted
verification_mode: $vmode
created: 2026-01-01
updated: 2026-01-01
---
# Fast mode fixture

- **REQ-001:** Run fast checks.
- **AC-001:** Task check passes.
- **AC-002:** Suite check passes.
EOF
  cat > "$spec/plan.md" <<'EOF'
---
plan_for: 001-fast
status: accepted
---
# Plan

Implements REQ-001.
EOF
  cat > "$spec/tasks.md" <<'EOF'
---
tasks_for: 001-fast
status: in-progress
created: 2026-01-01
updated: 2026-01-01
---
# Tasks

## Backend

- [ ] **T001** — Implement app behavior
  - *Files:* `src/app.sh`, `tests/task-check.sh`
  - *Acceptance:* task check passes
  - *Verify:* `bash tests/task-check.sh` → task ok
  - *Refs:* REQ-001, AC-001, AC-002

## Reality Check

- [ ] **T002** — Opponent review
  - *Agent:* `agents/opponent.agent.md`
  - *Acceptance:* CLEARED
  - *Refs:* REQ-001, AC-001, AC-002

- [ ] **T003** — Reality check
  - *Agent:* `agents/reality-check.agent.md`
  - *Acceptance:* READY
  - *Refs:* AC-001, AC-002

## Ship

- [ ] **T004** — Open PR
  - *Acceptance:* PR opened
EOF
  cat > "$spec/STATUS.md" <<'EOF'
---
spec: 001-fast
phase: implement
branch: none
worktree: none
plan_review: SOUND
opponent: not-run
reality_check: not-run
updated: 2026-01-01
---
# Status

## Decisions log

- 2026-01-01 — initialized fixture
EOF
  fixture_git -C "$proj" init -q && fixture_git -C "$proj" add . && fixture_git -C "$proj" commit -qm init \
    || fixture_build_failed "make_fast_git_spec $name"
  repo="$(cd "$proj" && pwd -P)"
  printf '%s\n' "$repo/.specify/specs/001-$name"
}

fast_report() { # <gate> <round> <verdict> <out-file> [matrix-verdict]
  local gate="$1" round="$2" verdict="$3" out="$4" mv="${5:-PASS}"
  {
    printf '## Round %s\n**Round:** %s\n**Timestamp:** %s\n**Verdict:** %s\n' \
      "$round" "$round" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$verdict"
    if [[ "$gate" == reality-check ]]; then
      printf '\n| AC | Criterion | Evidence | Affected | Verdict |\n|---|---|---|---|---|\n'
      printf '| AC-001 | Task check passes | suite | fp | %s |\n' "$mv"
      printf '| AC-002 | Suite check passes | suite | fp | PASS |\n'
    fi
    printf '<!-- gate-round-end: %s:%s -->\n' "$gate" "$round"
  } > "$out"
}

test_new_spec_defaults_to_fast_and_honors_config_precedence() {
  local proj="$SANDBOX/newspec-proj" gcfg="$SANDBOX/global.gitconfig" spec_dir
  mkdir -p "$proj/.specify"
  fixture_git -C "$proj" init -q || t_fail 'git init failed'
  : > "$gcfg"
  # 1. Default with no config anywhere is fast (not verification_contract: 1).
  run_rc 0 env GIT_CONFIG_GLOBAL="$gcfg" GIT_CONFIG_NOSYSTEM=1 \
    "$SCRIPTS/new-spec.sh" --project "$proj" "Default fast spec"
  spec_dir="$OUT"
  assert_contains "$(cat "$spec_dir/spec.md")" 'verification_mode: fast'
  assert_not_contains "$(sed -n '1,12p' "$spec_dir/spec.md")" '^verification_contract:'

  # 2. Global git config overrides built-in default.
  git config --file "$gcfg" sdd.verificationMode off
  run_rc 0 env GIT_CONFIG_GLOBAL="$gcfg" GIT_CONFIG_NOSYSTEM=1 \
    "$SCRIPTS/new-spec.sh" --project "$proj" "Git global off spec"
  assert_contains "$(cat "$OUT/spec.md")" 'verification_mode: off'

  # 3. Project stack.yml overrides global git config.
  printf 'stacks: []\nverification_mode: strict\n' > "$proj/.specify/stack.yml"
  run_rc 0 env GIT_CONFIG_GLOBAL="$gcfg" GIT_CONFIG_NOSYSTEM=1 \
    "$SCRIPTS/new-spec.sh" --project "$proj" "Stack strict spec"
  assert_contains "$(cat "$OUT/spec.md")" 'verification_contract: 1'

  # 4. Env SDD_VERIFICATION_MODE overrides stack.yml.
  run_rc 0 env GIT_CONFIG_GLOBAL="$gcfg" GIT_CONFIG_NOSYSTEM=1 SDD_VERIFICATION_MODE=fast \
    "$SCRIPTS/new-spec.sh" --project "$proj" "Env fast spec"
  assert_contains "$(cat "$OUT/spec.md")" 'verification_mode: fast'

  # 5. CLI --verification flag overrides env and stack.yml.
  run_rc 0 env GIT_CONFIG_GLOBAL="$gcfg" GIT_CONFIG_NOSYSTEM=1 SDD_VERIFICATION_MODE=strict \
    "$SCRIPTS/new-spec.sh" --project "$proj" --verification off "Flag off spec"
  assert_contains "$(cat "$OUT/spec.md")" 'verification_mode: off'

  # 6. Invalid --verification fails closed with exit 2.
  run_rc 2 "$SCRIPTS/new-spec.sh" --project "$proj" --verification bogus "Bad mode"
  assert_contains "$OUT" 'invalid --verification mode'
}

test_policy_config_grammar_and_validation() {
  local spec repo stack bad count=0 key val
  spec="$(make_fast_git_spec policycfg fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  stack="$repo/.specify/stack.yml"
  cat > "$stack" <<'EOF'
stacks: []
gate_checks:
  - 'bash tests/suite.sh'
verification_mode: fast
verification_floor: before-gates
verification_rerun_tasks: false
verification_checkpoints: configured
verification_round_cap: 08
EOF
  run_rc 0 bash -c '. "$1"; vf_config "$2" "" "$3"' _ "$SCRIPTS/verification-lib.sh" "$stack" "$SANDBOX/cfg"
  # meta.nul keeps its exact 3 keys for backwards compatibility.
  while IFS= read -r -d '' key && IFS= read -r -d '' val; do
    : "$key" "$val"
    count=$((count+1))
  done < "$SANDBOX/cfg/meta.nul"
  assert_eq 3 "$count" 'meta.nul must keep exactly 3 keys'
  # Resolved mode via spec-gate.sh mode (note 08 normalized base-10 -> 8).
  run_rc 0 env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "$SCRIPTS/spec-gate.sh" mode "$spec"
  assert_eq 'mode=fast floor=before-gates rerun_tasks=false checkpoints=configured round_cap=8' "$OUT"
  # Env override takes highest precedence.
  run_rc 0 env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    SDD_VERIFICATION_MODE=off SDD_VERIFICATION_ROUND_CAP=5 "$SCRIPTS/spec-gate.sh" mode "$spec"
  assert_eq 'mode=off floor=before-gates rerun_tasks=false checkpoints=configured round_cap=5' "$OUT"
  # Invalid values in stack.yml fail closed with file:line diagnostic.
  for bad in \
    'verification_mode: turbo' \
    'verification_floor: always' \
    'verification_rerun_tasks: yes' \
    'verification_checkpoints: all' \
    'verification_round_cap: -1' \
    'verification_round_cap: abc' \
    $'verification_mode: fast\n  - nested' \
    'verification_unknown: fast'; do
    printf 'stacks: []\n%s\n' "$bad" > "$stack"
    run_rc 1 bash -c '. "$1"; vf_config "$2" "" "$3"' _ "$SCRIPTS/verification-lib.sh" "$stack" "$SANDBOX/bad-cfg"
    assert_contains "$OUT" "$stack:" "invalid policy rejected with path:line ($bad)"
    rm -rf "$SANDBOX/bad-cfg"
  done
  # Invalid env var fails closed (exit 3).
  printf 'stacks: []\n' > "$stack"
  run_rc 3 env SDD_VERIFICATION_MODE=nope "$SCRIPTS/spec-gate.sh" mode "$spec"
  assert_contains "$OUT" 'invalid verification_mode'
}

test_fast_mode_end_to_end_caching_and_first_and_rc_deferral() {
  local spec repo floor1 floor2 res report head
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec faste2e fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  fixture_git -C "$repo" branch dev
  fixture_git -C "$repo" checkout -qb "spec/${spec##*/}"

  # 1. spec-run.sh --from-task --summary runs Verify, emits 1-line bounded summary, ticks directly.
  run_rc 0 "$SCRIPTS/spec-run.sh" "$spec" T001 --cwd "$repo" --from-task --summary
  assert_contains "$OUT" 'task=T001 mode=fast exit=0'
  assert_contains "$(cat "$spec/tasks.md")" '- [x] **T001**'
  assert_eq x "$(cat "$SANDBOX/faste2e-task-count")" 'task ran once during spec-run'

  # 2. Checkpoints default to off in fast mode: instant skip, zero executions.
  run_rc 0 "$SCRIPTS/spec-gate.sh" checkpoint "$spec" Backend
  assert_contains "$OUT" 'checkpoint=skipped mode=fast checkpoints=off'
  [[ ! -e "$SANDBOX/faste2e-stage-count" ]] || t_fail 'stage checkpoint ran when checkpoints=off'

  # 3. Floor before Opponent R1: runs static checkers + gate_checks ONCE, never re-runs T001.
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent
  assert_contains "$OUT" 'mode=fast suite=ran'
  assert_contains "$OUT" 'executed=4 cache-hits=0'
  assert_eq x "$(cat "$SANDBOX/faste2e-task-count")" 'fast floor must not re-run historical task Verify'
  assert_eq x "$(cat "$SANDBOX/faste2e-suite-count")" 'gate_checks ran once on R1'
  floor1="$(cat "$spec/notes/verification/floor-latest")"

  # 4. Bookkeeping-only edits keep the fast fingerprint identical -> 100% cache hit!
  printf '\n## Note\n' >> "$spec/notes/evidence.md"
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent
  assert_contains "$OUT" 'executed=0 cache-hits=4'
  assert_eq x "$(cat "$SANDBOX/faste2e-suite-count")" 'unchanged tree reused cached suite'

  # 5. Opponent R1 returns CHALLENGED.
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --floor "$floor1"
  assert_contains "$OUT" 'round=1 gate=opponent mode=fast'
  report="$SANDBOX/opp-r1.md"
  fast_report opponent 1 CHALLENGED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"
  assert_contains "$OUT" 'round completed gate=opponent round=1 verdict=CHALLENGED'

  # 6. Fix code after CHALLENGED -> Opponent R2 floor under first-and-rc DEFERS full suite!
  printf '# fix for round 1\n' >> "$repo/src/app.sh"
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent
  assert_contains "$OUT" 'mode=fast suite=deferred'
  assert_contains "$OUT" 'executed=3 cache-hits=0'
  assert_eq x "$(cat "$SANDBOX/faste2e-suite-count")" 'first-and-rc deferred heavy suite on opponent R2'
  floor2="$(cat "$spec/notes/verification/floor-latest")"

  # 7. Opponent R2 reserves against the deferred floor and returns CLEARED.
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --floor "$floor2"
  assert_contains "$OUT" 'round=2 gate=opponent mode=fast'
  report="$SANDBOX/opp-r2.md"
  fast_report opponent 2 CLEARED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"
  assert_contains "$OUT" 'verdict=CLEARED'

  # 8. Reality-check CANNOT reserve against a deferred floor — full suite is mandatory before RC!
  run_rc 3 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --floor "$floor2"
  assert_contains "$OUT" 'floor suite deferred'

  # 9. Floor for reality-check runs full suite ONCE and reuses the 3 cached static checkers!
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate reality-check
  assert_contains "$OUT" 'mode=fast suite=ran'
  assert_contains "$OUT" 'executed=1 cache-hits=3'
  assert_eq xx "$(cat "$SANDBOX/faste2e-suite-count")" 'full suite ran once before reality-check'

  # 10. Reality-check reserves; READY with a FAIL AC row is refused; clean READY completes.
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check
  res="$OUT"; : "$res"
  report="$SANDBOX/rc-bad.md"
  fast_report reality-check 1 READY "$report" FAIL
  run_rc 3 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --complete "$report"
  assert_contains "$OUT" 'READY contains unsupported row'
  report="$SANDBOX/rc-good.md"
  fast_report reality-check 1 READY "$report" PASS
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --complete "$report"
  assert_contains "$OUT" 'round completed gate=reality-check round=1 verdict=READY'

  # 11. spec-pr.sh --verify-head refuses uncommitted code edits, passes once committed.
  . "$SCRIPTS/lib.sh"
  fm_set "$spec/STATUS.md" opponent CLEARED
  fm_set "$spec/STATUS.md" reality_check READY
  run_rc 4 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_contains "$OUT" 'commit reviewed changes'
  fixture_git -C "$repo" add src/app.sh "$spec/tasks.md" "$spec/STATUS.md" && fixture_git -C "$repo" commit -qm 'land fast spec'
  head="$(fixture_git -C "$repo" rev-parse HEAD)"
  run_rc 0 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_eq "$head" "$OUT" 'fast release check verified clean committed HEAD'

  # 12. spec-gate.sh tally still parses fast floor execution counts cleanly.
  run_rc 0 "$SCRIPTS/spec-gate.sh" tally "$spec"
  assert_contains "$OUT" 'check-executions='
  assert_contains "$OUT" 'cache-hits='
}

test_fast_mode_checkpoints_configured_and_before_gates_and_force_suite() {
  local spec repo report
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec fastopts fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  printf 'verification_checkpoints: configured\n' >> "$repo/.specify/stack.yml"

  # Configured stage runs its checkpoint command (and caches on repeat), unconfigured stage skips.
  run_rc 0 "$SCRIPTS/spec-gate.sh" checkpoint "$spec" Backend
  assert_contains "$OUT" 'executed=1 cache-hits=0'
  assert_eq x "$(cat "$SANDBOX/fastopts-stage-count")"
  run_rc 0 "$SCRIPTS/spec-gate.sh" checkpoint "$spec" Backend
  assert_contains "$OUT" 'executed=0 cache-hits=1'
  assert_eq x "$(cat "$SANDBOX/fastopts-stage-count")" 'checkpoint reused cached stage check'
  run_rc 0 "$SCRIPTS/spec-gate.sh" checkpoint "$spec" Docs
  assert_contains "$OUT" 'reason=no-stage-commands'

  # --force-suite forces gate_checks even on Opponent R2 under first-and-rc.
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  report="$SANDBOX/opt-r1.md"
  fast_report opponent 1 CHALLENGED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"
  printf '# edit 1\n' >> "$repo/src/app.sh"
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent --force-suite
  assert_contains "$OUT" 'suite=ran'
  assert_eq xx "$(cat "$SANDBOX/fastopts-suite-count")" '--force-suite ran gate_checks on R2'

  # verification_floor: before-gates also runs gate_checks on Opponent R2 without --force-suite.
  printf 'verification_floor: before-gates\n' >> "$repo/.specify/stack.yml"
  printf '# edit 2\n' >> "$repo/src/app.sh"
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent
  assert_contains "$OUT" 'suite=ran'
  assert_eq xxx "$(cat "$SANDBOX/fastopts-suite-count")" 'before-gates ran gate_checks on R2'
}

test_off_mode_skips_floors_and_honors_configurable_round_cap() {
  local spec repo report
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec offspec off)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  printf 'verification_round_cap: 2\n' >> "$repo/.specify/stack.yml"

  # Floor and checkpoint skip immediately with zero command execution.
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate opponent
  assert_contains "$OUT" 'FLOOR-skipped mode=off floor=off'
  run_rc 0 "$SCRIPTS/spec-gate.sh" checkpoint "$spec" Backend
  assert_contains "$OUT" 'checkpoint=skipped mode=off checkpoints=off'
  [[ ! -e "$SANDBOX/offspec-suite-count" ]] || t_fail 'suite ran in off mode'

  # Round cap=2 allows rounds 1-2 without any floor, then refuses round 3 (exit 4).
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  assert_contains "$OUT" 'round=1 gate=opponent mode=off'
  report="$SANDBOX/off-r1.md"; fast_report opponent 1 CHALLENGED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"

  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  assert_contains "$OUT" 'round=2 gate=opponent mode=off'
  report="$SANDBOX/off-r2.md"; fast_report opponent 2 CHALLENGED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"

  run_rc 4 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  assert_contains "$OUT" 'round authorization denied'

  # round_cap=0 disables the round cap completely.
  run_rc 0 env SDD_VERIFICATION_ROUND_CAP=0 "$SCRIPTS/spec-gate.sh" waiver "$spec" opponent 3
  assert_contains "$OUT" 'round cap disabled'
  run_rc 0 env SDD_VERIFICATION_ROUND_CAP=0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  assert_contains "$OUT" 'round=3 gate=opponent mode=off'
}

test_strict_mode_perf_fixes_single_snapshot_matrix_and_reuse_and_rerun_opt_out() {
  local spec repo kit lib gate cap floor res report id text digest tmp
  spec="$(make_verification_git_dir strictperf)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  kit="$SANDBOX/perf-kit"; mkdir -p "$kit"
  copy_kit "$KIT_DIR" "$kit" scripts || fixture_build_failed 'strictperf kit scripts'
  gate="$kit/scripts/spec-gate.sh"
  lib="$kit/scripts/verification-lib.sh"
  # Instrument vf_snapshot calls.
  awk '{print} /^vf_snapshot\(\) \(/ {print "  printf x >> \"$SANDBOX/strict-snaps\""}' "$lib" > "$lib.tmp" && mv "$lib.tmp" "$lib"
  printf '#!/usr/bin/env bash\n# AC-002 AC-003 AC-004\necho static\n' > "$repo/tests/static.sh"
  cat > "$repo/.specify/stack.yml" <<'EOF'
stacks: []
gate_checks:
  - 'bash tests/check.sh'
  - 'bash tests/static.sh'
reuse_checks:
  - 'bash tests/check.sh'
  - 'bash tests/static.sh'
verification_tools:
  - 'bash'
verification_inputs: []
EOF

  # 1. Run strict floor once, then run again on unchanged tree: reuse takes 0 extra
  # snapshots inside vf_gate_execute (only boundary start+end + 3 uncached checkers x 2 + spec-evidence inner 2).
  run_rc 0 bash "$gate" floor "$spec"
  floor="$(cat "$spec/notes/verification/floor-latest")"
  cap="$(tr '\000' '\n' < "$spec/notes/verification/floors/$floor/commands.nul" | awk 'NR==23 {print; exit}')"
  # Pick the first gate_check capture from commands.nul reliably.
  cap="$(bash -c '
    f=()
    while IFS= read -r -d "" v; do
      f+=("$v"); (( ${#f[@]} == 6 )) || continue
      if [[ "${f[0]}" == gate_check ]]; then printf "%s\n" "${f[4]}"; exit 0; fi
      f=()
    done < "$1"
  ' _ "$spec/notes/verification/floors/$floor/commands.nul")"
  [[ -n "$cap" ]] || t_fail 'no gate_check capture found in strict floor'

  # 2. Reality-check matrix with 4 ACs (all PASS): vf_reality_matrix snapshots ONCE per repo, not 4x!
  run_rc 0 bash "$gate" round "$spec" reality-check --floor "$floor"
  res="$OUT"
  local src stamp
  src="$(printf '%s' "$res" | sed -n 's/.* source=\([^ ]*\).*/\1/p')"
  stamp="$(printf '%s' "$res" | sed -n 's/.* reserved=\([^ ]*\).*/\1/p')"
  report="$SANDBOX/strict-rc.md"
  tmp="$SANDBOX/strict-acs"
  bash -c '. "$1"; vf_ac_catalog "$2" "$3"' _ "$SCRIPTS/verification-lib.sh" "$spec" "$tmp"
  {
    printf '## Round 1\n**Round:** 1\n**Timestamp:** %s\n**Source:** %s\n**Floor:** %s\n' "$stamp" "$src" "$floor"
    printf '**Verdict:** READY\n### Summary\nAll ACs checked.\n### Constitution check\n- PASS\n### Re-run conditions\n- none\n### AC matrix\n'
    printf '| AC | Criterion / revision | Evidence | Affected inputs | Verdict |\n|---|---|---|---|---|\n'
    while IFS= read -r -d '' id && IFS= read -r -d '' text && IFS= read -r -d '' digest; do
      printf '| %s | %s; sha256:%s | %s; review: verified in strict perf test | %s | PASS |\n' "$id" "$text" "$digest" "$cap" "$src"
    done < "$tmp"
    printf '<!-- gate-round-end: reality-check:1 -->\n'
  } > "$report"
  : > "$SANDBOX/strict-snaps"
  run_rc 0 bash "$gate" round "$spec" reality-check --complete "$report"
  # vf_floor_validate takes 2 snapshots + vf_reality_matrix takes 1 cached snapshot (not 4!) = 3 total.
  assert_eq xxx "$(cat "$SANDBOX/strict-snaps")" 'vf_reality_matrix must take 1 snapshot across all 4 ACs, not 4'

  # 3. Strict mode with verification_rerun_tasks: false skips re-running completed [x] tasks.
  run_rc 0 "$kit/scripts/spec-run.sh" "$spec" T001 --cwd "$repo" --from-task --no-tick --summary --return
  mkdir -p "$spec/notes/verification/returns"
  printf '%s\n' "$OUT" > "$spec/notes/verification/returns/T001.txt"
  run_rc 0 bash "$gate" accept "$spec" T001 "$spec/notes/verification/returns/T001.txt"
  printf '\n# mutate after T001 accept\n' >> "$repo/src/parser.sh"
  printf 'verification_rerun_tasks: false\n' >> "$repo/.specify/stack.yml"
  run_rc 0 bash "$gate" floor "$spec"
  # 3 checkers + 2 gate_checks = 5 executed; T001 was NOT re-executed (would be 6).
  assert_contains "$OUT" 'executed=5'
}

test_new_spec_gitignore_covers_fast_cache() {
  local proj="$SANDBOX/gitignore-proj" spec_dir
  mkdir -p "$proj/.specify"
  fixture_git -C "$proj" init -q || t_fail 'git init failed'
  run_rc 0 env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    "$SCRIPTS/new-spec.sh" --project "$proj" "Cache ignore check"
  spec_dir="$OUT"
  assert_contains "$(cat "$spec_dir/notes/.gitignore")" '/verification/fast-cache/'
  mkdir -p "$spec_dir/notes/verification/fast-cache"
  printf 'fp=abc\n' > "$spec_dir/notes/verification/fast-cache/deadbeef.ok"
  fixture_git -C "$proj" add "$spec_dir"
  assert_not_contains "$(fixture_git -C "$proj" status --porcelain)" 'deadbeef.ok' \
    'fast-cache must remain ignored by git status'
}

test_fast_parallel_workers_locking_and_return_accept() {
  local spec repo ret fake pids=() i t
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec fastpar fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  # Add 3 more [P] tasks so we can exercise real concurrent ticking + return/accept.
  cat > "$spec/tasks.md" <<'EOF'
---
tasks_for: 001-fastpar
status: in-progress
created: 2026-01-01
updated: 2026-01-01
---
# Tasks

## Backend

- [ ] **T001** [P] — Task one
  - *Files:* `src/app.sh`
  - *Acceptance:* check 1 passes
  - *Verify:* `bash tests/task-check.sh` → task ok
  - *Refs:* REQ-001, AC-001

- [ ] **T002** [P] — Task two
  - *Files:* `tests/task-check.sh`
  - *Acceptance:* check 2 passes
  - *Verify:* `bash tests/task-check.sh` → task ok
  - *Refs:* REQ-001, AC-001

- [ ] **T003** [P] — Task three
  - *Files:* `tests/suite.sh`
  - *Acceptance:* check 3 passes
  - *Verify:* `bash tests/task-check.sh` → task ok
  - *Refs:* REQ-001, AC-002

- [ ] **T004** [P] — Task four
  - *Files:* `tests/stage-check.sh`
  - *Acceptance:* check 4 passes
  - *Verify:* `bash tests/task-check.sh` → task ok
  - *Refs:* REQ-001, AC-002

## Reality Check

- [ ] **T005** — Opponent review
  - *Agent:* `agents/opponent.agent.md`
  - *Acceptance:* CLEARED
  - *Refs:* REQ-001, AC-001, AC-002

- [ ] **T006** — Reality check
  - *Agent:* `agents/reality-check.agent.md`
  - *Acceptance:* READY
  - *Refs:* AC-001, AC-002
EOF
  fixture_git -C "$repo" add "$spec/tasks.md" && fixture_git -C "$repo" commit -qm 'add parallel tasks'

  # 1. Worker --from-task --no-tick --summary --return works in fast mode (zero snapshots).
  run_rc 0 "$SCRIPTS/spec-run.sh" "$spec" T001 --cwd "$repo" --from-task --no-tick --summary --return
  assert_contains "$OUT" 'Verification-Return: fast'
  assert_contains "$OUT" 'Task: T001'
  assert_contains "$OUT" 'Receipt: FAST-'
  assert_contains "$(cat "$spec/tasks.md")" '- [ ] **T001**' 'no-tick leaves tasks.md untouched'
  mkdir -p "$spec/notes/verification/returns"
  ret="$spec/notes/verification/returns/T001.txt"
  printf '%s\n' "$OUT" > "$ret"

  # 2. Forged receipt is rejected (anti-fabrication intact in fast mode).
  fake="$spec/notes/verification/returns/fake.txt"
  printf 'Verification-Return: fast\nTask: T001\nReceipt: FAST-000000000000\nDigest: sha256:000000000000\n' > "$fake"
  run_rc 3 "$SCRIPTS/spec-gate.sh" accept "$spec" T001 "$fake"
  assert_contains "$OUT" 'not found'
  assert_contains "$(cat "$spec/tasks.md")" '- [ ] **T001**' 'forged receipt must not tick task'

  # 3. Real receipt accepted cleanly via spec-gate.sh accept.
  run_rc 0 "$SCRIPTS/spec-gate.sh" accept "$spec" T001 "$ret"
  assert_contains "$OUT" 'accept accepted task=T001 mode=fast receipt=FAST-'
  assert_contains "$(cat "$spec/tasks.md")" '- [x] **T001**'

  # 4. Concurrent [P] spec-run.sh direct ticking across T002, T003, T004 drops ZERO ticks.
  for t in T002 T003 T004; do
    "$SCRIPTS/spec-run.sh" "$spec" "$t" --cwd "$repo" --from-task --summary > "$SANDBOX/par-$t.out" 2>&1 &
    pids+=("$!")
  done
  for i in "${pids[@]}"; do wait "$i" || t_fail "parallel worker pid $i failed"; done
  for t in T001 T002 T003 T004; do
    assert_contains "$(cat "$spec/tasks.md")" "- [x] **$t**" "parallel tick preserved for $t"
    assert_contains "$(cat "$spec/notes/evidence.md")" "## $t — " "evidence preserved for $t"
  done
}

test_fast_floor_summary_receipt_and_ensure_floor_one_call() {
  local spec repo sum_path report
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec fastone fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  run_rc 0 "$SCRIPTS/spec-run.sh" "$spec" T001 --cwd "$repo" --from-task --summary

  # 1. Single call: round --ensure-floor runs floor + writes compact summary.txt + reserves R1.
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --ensure-floor
  assert_contains "$OUT" 'round=1 gate=opponent mode=fast'
  assert_contains "$OUT" 'summary='
  sum_path="$(printf '%s' "$OUT" | sed -n 's/.* summary=\([^ ]*\).*/\1/p')"
  [[ -f "$sum_path" ]] || t_fail "summary.txt missing at $sum_path"
  assert_contains "$(cat "$sum_path")" '[PASS executed] gate_check | bash tests/suite.sh | suite ok'
  assert_contains "$(cat "$sum_path")" '[PASS executed] checker:sdd-analyze'
  assert_eq x "$(cat "$SANDBOX/fastone-suite-count")" 'ensure-floor ran suite once'

  # Complete opponent R1 as CHALLENGED.
  report="$SANDBOX/one-opp1.md"; fast_report opponent 1 CHALLENGED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"

  # 2. Break src/app.sh and confirm --ensure-floor surfaces failure diagnostics (never swallows).
  printf 'value=broken\n' > "$repo/src/app.sh"
  run_rc 1 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --ensure-floor --force-suite
  assert_contains "$OUT" 'check=gate_check' 'ensure-floor must surface failing check diagnostics'
  assert_eq xx "$(cat "$SANDBOX/fastone-suite-count")" 'broken --force-suite executed and failed'
  printf 'value=good\n# fixed\n' > "$repo/src/app.sh"

  # 3. Opponent R2 with --ensure-floor auto-defers gate_checks under first-and-rc.
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --ensure-floor
  assert_contains "$OUT" 'round=2 gate=opponent mode=fast'
  assert_eq xx "$(cat "$SANDBOX/fastone-suite-count")" 'ensure-floor deferred suite on opponent R2'
  report="$SANDBOX/one-opp2.md"; fast_report opponent 2 CLEARED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"

  # 4. Reality-check --ensure-floor detects deferred floor, runs full suite, caches static checkers!
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --ensure-floor
  assert_contains "$OUT" 'round=1 gate=reality-check mode=fast'
  sum_path="$(printf '%s' "$OUT" | sed -n 's/.* summary=\([^ ]*\).*/\1/p')"
  assert_contains "$(cat "$sum_path")" '[PASS cached] checker:sdd-analyze'
  assert_contains "$(cat "$sum_path")" '[PASS executed] gate_check | bash tests/suite.sh | suite ok'
  assert_eq xxx "$(cat "$SANDBOX/fastone-suite-count")" 'ensure-floor ran full suite before reality-check'
}

changed_checks() { # <want-rc> <spec> <repo>...; OUT is any message plus the record
  local want="$1" spec="$2"; shift 2
  printf '%s\0' "$@" > "$SANDBOX/roots.nul"
  run_rc "$want" env HUB_DIR="$KIT_DIR" bash -c '. "$1/lib.sh"; . "$1/verification-lib.sh"
    vf_changed_checks "$2" "$3/roots.nul" "$3/changed-checks.txt"; rc=$?; cat "$3/changed-checks.txt"; exit "$rc"' \
    _ "$SCRIPTS" "$spec" "$SANDBOX"
}

test_floor_lists_what_a_branch_did_to_its_checks() {
  local spec repo rec
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec checks fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  mkdir -p "$repo/scripts"
  printf 'exit 0\n' > "$repo/scripts/gate.sh"
  printf "stacks: []\ngate_checks:\n  - 'bash tests/suite.sh'\n  - 'bash scripts/gate.sh'\n" > "$repo/.specify/stack.yml"
  fixture_git -C "$repo" add . && fixture_git -C "$repo" commit -qm 'gate script'
  fixture_git -C "$repo" branch -M dev
  changed_checks 0 "$spec" "$repo"
  assert_contains "$OUT" 'floor notice:' 'a comparison that did not happen must be said'
  assert_contains "$OUT" 'not compared, it has no branch point from dev'

  # Ordinary work is not listed: product code, new tests, the spec's own files.
  fixture_git -C "$repo" checkout -qb "spec/${spec##*/}"
  printf '# more\n' >> "$repo/src/app.sh"
  printf 'exit 0\n' > "$repo/tests/new.sh"
  printf '\nMore.\n' >> "$spec/plan.md"
  fixture_git -C "$repo" add . && fixture_git -C "$repo" commit -qm work
  changed_checks 0 "$spec" "$repo"
  assert_contains "$OUT" 'existing tests and check settings unchanged'

  # Nor is what others merged into the base, while the local copy of it is behind.
  fixture_git -C "$repo" checkout -qb upstream dev
  printf 'exit 0\n' >> "$repo/tests/stage-check.sh"
  fixture_git -C "$repo" commit -qam 'merged by others'
  fixture_git -C "$repo" update-ref refs/remotes/origin/dev upstream
  fixture_git -C "$repo" checkout -q "spec/${spec##*/}"
  fixture_git -C "$repo" merge -q --no-edit upstream
  changed_checks 0 "$spec" "$repo"
  assert_contains "$OUT" 'existing tests and check settings unchanged'

  # Loosened checks still pass, so the floor lists each one, committed or not.
  printf '#!/usr/bin/env bash\n# AC-001 AC-002\necho "suite ok"\n' > "$repo/tests/suite.sh"
  printf 'true\n' > "$repo/scripts/gate.sh"
  printf 'src\n' > "$repo/.eslintignore"
  rm "$repo/tests/stage-check.sh"
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_contains "$OUT" 'floor notice: changed tests and check settings'
  rec="$(cat "$spec/notes/verification/floors/$(cat "$spec/notes/verification/floor-latest")/changed-checks.txt")"
  assert_contains "$rec" 'tests/suite.sh'
  assert_contains "$rec" 'tests/stage-check.sh (gone)'
  assert_contains "$rec" 'scripts/gate.sh' 'a script that a gate command runs'
  assert_contains "$rec" '.eslintignore (new, not committed)'
  assert_not_contains "$rec" 'src/app.sh'
  assert_not_contains "$rec" 'tests/new.sh'
}

test_floor_refuses_a_gate_command_the_branch_dropped() {
  local spec repo branch stack id other dropped='dropped a gate_checks command that dev has: bash tests/suite.sh'
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec dropped fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  branch="spec/${spec##*/}"
  stack="$repo/.specify/stack.yml"
  fixture_git -C "$repo" branch -M dev
  fixture_git -C "$repo" checkout -qb "$branch"

  # Adding a command is fine; dropping or rewording one stops both kinds of floor.
  printf "stacks: []\ngate_checks:\n  - 'bash tests/suite.sh'\n  - 'true'\n" > "$stack"
  changed_checks 0 "$spec" "$repo"
  printf "stacks: []\ngate_checks:\n  - 'bash tests/suite.sh || true'\n" > "$stack"
  run_rc 3 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_contains "$OUT" "$dropped"
  run_rc 3 env SDD_VERIFICATION_MODE=strict "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_contains "$OUT" "$dropped"

  # A planned task or a review follow-up may drop one; the implementer's own
  # follow-ups may not, and permission covers only the task's repository.
  cp "$spec/tasks.md" "$SANDBOX/tasks"
  for id in T001c1 T001o1 T001r1 T005; do
    { cat "$SANDBOX/tasks"; printf '\n- [ ] **%s** — Change the gate\n  - *Files:* `.specify/stack.yml`\n' "$id"; } > "$spec/tasks.md"
    case "$id" in
      T001r1|T005) changed_checks 0 "$spec" "$repo"
        assert_contains "$OUT" "gate_checks no longer runs: bash tests/suite.sh ($id lists .specify/stack.yml)";;
      *) changed_checks 3 "$spec" "$repo"
        assert_contains "$OUT" "$dropped" "$id is no permission";;
    esac
  done
  cp -R "$repo" "$SANDBOX/other"
  other="$(cd "$SANDBOX/other" && pwd -P)"
  changed_checks 3 "$spec" "$other" "$repo"
  assert_contains "$OUT" "the branch in $repo $dropped"
  assert_not_contains "$OUT" "the branch in $other $dropped"
  cp "$SANDBOX/tasks" "$spec/tasks.md"

  # Not this branch's doing: it was cut from another base, or dev dropped it too.
  fixture_git -C "$repo" commit -qam reworded
  fixture_git -C "$repo" branch release
  changed_checks 3 "$spec" "$repo"
  fixture_git -C "$repo" config "branch.$branch.sddBase" release
  changed_checks 0 "$spec" "$repo"
  assert_contains "$OUT" 'since release'
  fixture_git -C "$repo" branch -qD release
  changed_checks 3 "$spec" "$repo"
  fixture_git -C "$repo" worktree add -q "$SANDBOX/dev" dev
  cp "$stack" "$SANDBOX/dev/.specify/stack.yml"
  fixture_git -C "$SANDBOX/dev" commit -qam 'reworded there as well'
  changed_checks 0 "$spec" "$repo"
}

no_way_through() { # <spec> <what changed>: no floor, no round, no PR
  local gap='floor gap: this branch switched its own checks off since it left dev'
  run_rc 3 "$SCRIPTS/spec-gate.sh" floor "$1"
  assert_contains "$OUT" "$gap"; assert_contains "$OUT" "$2"
  run_rc 3 "$SCRIPTS/spec-gate.sh" round "$1" opponent
  assert_contains "$OUT" "$gap"; assert_contains "$OUT" "$2"
  run_rc 4 "$SCRIPTS/spec-pr.sh" --verify-head "$1"
  assert_contains "$OUT" "$gap"; assert_contains "$OUT" "$2"
}

test_a_branch_cannot_switch_its_own_checks_off() {
  local spec repo branch stack base
  local skipped='result=FLOOR-skipped mode=fast floor=off exit=0 executed=0 cache-hits=0'
  local unknown='floor notice: the checks are off, with no earlier version to compare that with'
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  mkdir "$SANDBOX/tmp" && export TMPDIR="$SANDBOX/tmp"
  . "$SCRIPTS/lib.sh"
  spec="$(make_fast_git_spec selfoff fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  branch="spec/${spec##*/}"
  stack="$repo/.specify/stack.yml"
  fm_set "$spec/STATUS.md" opponent CLEARED
  fm_set "$spec/STATUS.md" reality_check READY
  fixture_git -C "$repo" commit -qam 'claimed verdicts'
  fixture_git -C "$repo" branch -M dev
  fixture_git -C "$repo" checkout -qb "$branch"

  # Off in spec.md, which also wins over a floor setting.
  fm_set "$spec/spec.md" verification_mode off
  export SDD_VERIFICATION_FLOOR=before-gates
  no_way_through "$spec" "$spec/spec.md"$'\n  before: verification_mode: fast\n  now:    verification_mode: off\n'
  unset SDD_VERIFICATION_FLOOR
  # Without the line, the labels in STATUS.md would be the PR's only proof.
  sed '/^verification_mode:/d' "$spec/spec.md" > "$SANDBOX/spec.md" && cp "$SANDBOX/spec.md" "$spec/spec.md"
  run_rc 4 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_contains "$OUT" $'spec.md\n  before: verification_mode: fast\nPut it back'

  # Off in stack.yml, for a strict floor too.
  fixture_git -C "$repo" checkout -q -- .
  printf 'verification_floor: off\n' >> "$stack"
  no_way_through "$spec" "$stack"$'\n  now:    verification_floor: off\n'
  run_rc 3 env SDD_VERIFICATION_MODE=strict "$SCRIPTS/spec-gate.sh" floor "$spec"
  # Naming another base in the same file does not hide it.
  cp "$stack" "$SANDBOX/stack.yml"
  for base in "$branch" no-such-branch; do
    printf 'base_branch: %s\n' "$base" >> "$stack"
    no_way_through "$spec" "$stack"$'\n  now:    verification_floor: off\n'
    cp "$SANDBOX/stack.yml" "$stack"
  done
  # On the base itself there is no branch to blame, also when dev is not the base.
  fixture_git -C "$repo" checkout -qb main
  printf 'base_branch: main\n' >> "$stack"
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_contains "$OUT" "$unknown"
  cp "$SANDBOX/stack.yml" "$stack"
  fixture_git -C "$repo" checkout -q "$branch"

  # The user's own choice stands: the environment, git config, the base branch.
  run_rc 0 env SDD_VERIFICATION_FLOOR=off "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_eq "$skipped" "$OUT"
  fixture_git -C "$repo" config sdd.verificationFloor off
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_eq "$skipped" "$OUT"
  fixture_git -C "$repo" config --unset sdd.verificationFloor
  fixture_git -C "$repo" stash -q
  fixture_git -C "$repo" checkout -q dev
  fixture_git -C "$repo" stash pop -q
  fixture_git -C "$repo" commit -qam 'floor off for everyone'
  fixture_git -C "$repo" checkout -q "$branch"
  fixture_git -C "$repo" merge -q dev
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_eq "$skipped" "$OUT"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  run_rc 0 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_eq "$(fixture_git -C "$repo" rev-parse HEAD)" "$OUT"

  # A spec from before these settings: its floor runs and its PR goes by the
  # labels. That stays, but the branch cannot switch the floor off.
  fixture_git -C "$repo" checkout -q dev
  sed '/^verification_floor:/d' "$stack" > "$SANDBOX/stack.yml" && cp "$SANDBOX/stack.yml" "$stack"
  cp "$SANDBOX/spec.md" "$spec/spec.md"
  fixture_git -C "$repo" commit -qam 'no settings'
  fixture_git -C "$repo" checkout -q "$branch"
  fixture_git -C "$repo" merge -q dev
  run_rc 0 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_eq "$(fixture_git -C "$repo" rev-parse HEAD)" "$OUT"
  fm_set "$spec/spec.md" verification_mode off
  no_way_through "$spec" $'spec.md\n  now:    verification_mode: off\n'
  fm_set "$spec/spec.md" verification_mode fast
  fixture_git -C "$repo" config sdd.verificationFloor off
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_eq "$skipped" "$OUT" 'off in git config stands when the branch adds a mode'
  fixture_git -C "$repo" config --unset sdd.verificationFloor

  # A spec first committed on its own branch: that version says what it was.
  mv "$spec" "$SANDBOX/newborn"
  fixture_git -C "$repo" checkout -q dev
  rm -rf "$spec"
  fixture_git -C "$repo" commit -qam 'no spec here'
  fixture_git -C "$repo" checkout -qb spec/002-newborn
  spec="${spec%/*}/002-newborn"
  mv "$SANDBOX/newborn" "$spec"
  fm_set "$spec/spec.md" verification_mode off
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_contains "$OUT" "$unknown"
  fm_set "$spec/spec.md" verification_mode fast
  fixture_git -C "$repo" add . && fixture_git -C "$repo" commit -qm 'spec docs'
  fm_set "$spec/spec.md" verification_mode off
  fixture_git -C "$repo" commit -qam 'switched off'
  no_way_through "$spec" $'spec.md\n  before: verification_mode: fast\n  now:    verification_mode: off\n'
  fixture_git -C "$repo" reset -q --soft dev
  fixture_git -C "$repo" commit -qm 'spec docs, off from the start'
  run_rc 0 env SDD_VERIFICATION_FLOOR=before-gates "$SCRIPTS/spec-gate.sh" floor "$spec"
  assert_eq 'result=FLOOR-skipped mode=off floor=before-gates exit=0 executed=0 cache-hits=0' "$OUT"
  assert_eq '' "$(ls -A "$TMPDIR")" 'temporary files left behind'
}

test_fast_ready_ac_completeness_and_release_guard_sealed_rounds() {
  local spec repo report head
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec fastrel fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  fixture_git -C "$repo" branch dev
  fixture_git -C "$repo" checkout -qb "spec/${spec##*/}"
  run_rc 0 "$SCRIPTS/spec-run.sh" "$spec" T001 --cwd "$repo" --from-task --summary

  # 1. Missing floor gives actionable error (not cryptic 'floor identity invalid').
  run_rc 3 "$SCRIPTS/spec-gate.sh" round "$spec" opponent
  assert_contains "$OUT" 'floor missing:'

  # 2. Fake STATUS CLEARED/READY + floor WITHOUT sealed gate rounds MUST be refused by spec-pr.sh!
  . "$SCRIPTS/lib.sh"
  fm_set "$spec/STATUS.md" opponent CLEARED
  fm_set "$spec/STATUS.md" reality_check READY
  fixture_git -C "$repo" add "$spec/tasks.md" "$spec/STATUS.md" && fixture_git -C "$repo" commit -qm 'unreviewed'
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate reality-check
  run_rc 4 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_contains "$OUT" 'latest opponent round must be sealed with CLEARED'

  # 3. Reality-check READY missing AC-002 MUST be refused by vf_fast_matrix_check!
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --ensure-floor
  report="$SANDBOX/rel-opp1.md"; fast_report opponent 1 CLEARED "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" opponent --complete "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --ensure-floor
  report="$SANDBOX/rel-rc-missing.md"
  cat > "$report" <<EOF
## Round 1
**Round:** 1
**Timestamp:** $(date -u +%Y-%m-%dT%H:%M:%SZ)
**Verdict:** READY

| AC | Criterion | Evidence | Affected | Verdict |
|---|---|---|---|---|
| AC-001 | Task check passes | suite | fp | PASS |
<!-- gate-round-end: reality-check:1 -->
EOF
  run_rc 3 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --complete "$report"
  assert_contains "$OUT" 'READY missing AC-002'

  # Complete RC R1 with all ACs present.
  report="$SANDBOX/rel-rc1.md"; fast_report reality-check 1 READY "$report"
  run_rc 0 "$SCRIPTS/spec-gate.sh" round "$spec" reality-check --complete "$report"
  head="$(fixture_git -C "$repo" rev-parse HEAD)"
  run_rc 0 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_eq "$head" "$OUT"

  # 4. Editing code AFTER gates passed + refreshing floor ONLY must STILL be refused (stale gates)!
  printf '# unreviewed sneak edit\n' >> "$repo/src/app.sh"
  fixture_git -C "$repo" add src/app.sh && fixture_git -C "$repo" commit -qm 'sneak edit'
  run_rc 0 "$SCRIPTS/spec-gate.sh" floor "$spec" --gate reality-check
  run_rc 4 "$SCRIPTS/spec-pr.sh" --verify-head "$spec"
  assert_contains "$OUT" 'reviewed stale source'
}

test_fast_fingerprint_inputs_env_scoped_specs_and_fminv_analyze() {
  local spec repo fp1 fp2 fp3 fp4 sibling
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  spec="$(make_fast_git_spec fastfp fast)"
  repo="$(cd "$spec/../../.." && pwd -P)"
  printf 'ignored.env\n' > "$repo/.gitignore"
  printf 'KEY=1\n' > "$repo/ignored.env"
  cat >> "$repo/.specify/stack.yml" <<'EOF'
verification_inputs:
  - 'ignored.env'
verification_environment:
  - 'VF_FAST_ENV_PROBE'
EOF
  sibling="$repo/.specify/specs/002-sibling"
  mkdir -p "$sibling"
  printf '# Sibling v1\n' > "$sibling/spec.md"
  fixture_git -C "$repo" add .gitignore "$repo/.specify/stack.yml" "$sibling/spec.md" \
    && fixture_git -C "$repo" commit -qm 'inputs env sibling'

  fp_of() {
    env "$@" bash -c '. "$1"; vf_fast_fingerprint "$2" "$3"' _ "$SCRIPTS/verification-lib.sh" "$spec" "$repo"
  }

  fp1="$(fp_of VF_FAST_ENV_PROBE=alpha UNDECLARED_VAR=1)"
  # Undeclared env var does NOT invalidate fingerprint.
  fp2="$(fp_of VF_FAST_ENV_PROBE=alpha UNDECLARED_VAR=2)"
  assert_eq "$fp1" "$fp2" 'undeclared env var must not invalidate fast fingerprint'

  # Declared verification_environment DOES invalidate fingerprint.
  fp3="$(fp_of VF_FAST_ENV_PROBE=beta UNDECLARED_VAR=1)"
  [[ "$fp1" != "$fp3" ]] || t_fail 'declared verification_environment must invalidate fast fingerprint'

  # Declared gitignored verification_inputs file DOES invalidate fingerprint.
  printf 'KEY=2\n' > "$repo/ignored.env"
  fp4="$(fp_of VF_FAST_ENV_PROBE=alpha UNDECLARED_VAR=1)"
  [[ "$fp1" != "$fp4" ]] || t_fail 'declared verification_inputs must invalidate fast fingerprint'
  printf 'KEY=1\n' > "$repo/ignored.env"

  # Sibling spec edit DOES invalidate fingerprint (active-spec exclusion is scoped to $own).
  printf '# Sibling v2\n' > "$sibling/spec.md"
  fp4="$(fp_of VF_FAST_ENV_PROBE=alpha UNDECLARED_VAR=1)"
  [[ "$fp1" != "$fp4" ]] || t_fail 'sibling spec.md edit must not be silently excluded'

  # sdd-analyze.sh in fast mode validates authored FM/INV tables when present!
  cat >> "$spec/plan.md" <<'EOF'

## Failure modes

| ID | Failure mode | Test family |
|---|---|---|
| FM-001 | Silent drop on empty input | unit |
EOF
  # FM-001 is not yet referenced in tasks.md -> sdd-analyze fails!
  run_rc 1 "$SCRIPTS/sdd-analyze.sh" "$spec"
  assert_contains "$OUT" 'FM-001 is not referenced by any task'
  # Reference FM-001 in T001 -> sdd-analyze passes!
  sed 's/REQ-001, AC-001, AC-002/REQ-001, AC-001, AC-002, FM-001/' "$spec/tasks.md" > "$spec/tasks.md.tmp" \
    && mv "$spec/tasks.md.tmp" "$spec/tasks.md"
  run_rc 0 "$SCRIPTS/sdd-analyze.sh" "$spec"
  assert_contains "$OUT" 'fast verification mode bindings valid'
}

t_run_all
