#!/usr/bin/env bash
# test-harness-unhobbling.sh — tests for spec-report.sh, sdd-audit.sh,
# spec-dispatch.sh (--stage, --time-budget, resource signals, telemetry),
# spec-loop.sh (--granularity stage, --time-budget), and kit unhobbling invariants.

. "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

# --- spec-report.sh -----------------------------------------------------------

test_spec_report_add_dedup_list_count_and_secret_refusal() {
  local spec="$SANDBOX/proj/.specify/specs/001-demo"
  mkdir -p "$spec/notes"

  # Empty spec reports 0/0 cleanly.
  run_rc 0 "$SCRIPTS/spec-report.sh" count "$spec"
  assert_eq 'distinct=0 total=0' "$OUT"
  run_rc 0 "$SCRIPTS/spec-report.sh" list "$spec"
  assert_eq '' "$OUT"

  # First report records HR-001 with fixed calm ack and JSON-escaped detail.
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$spec" \
    --kind env --task T003 \
    --summary 'Missing "fixture" binary on PATH' \
    --detail 'exit 127 from C:\tools\check'
  assert_contains "$OUT" 'report recorded (HR-001, count=1); nobody will answer during this run'
  [[ -f "$spec/notes/verification/harness-reports.jsonl" ]] || t_fail 'harness-reports.jsonl not created'

  # Duplicate (kind, summary) increments count and preserves HR-001.
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$spec" \
    --kind env --summary 'Missing  "fixture"  binary on PATH'
  assert_contains "$OUT" 'report recorded (HR-001, count=2)'

  # Second distinct report gets HR-002.
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$spec" \
    --kind flaky --summary 'Network test timed out intermittently'
  assert_contains "$OUT" 'report recorded (HR-002, count=1)'

  run_rc 0 "$SCRIPTS/spec-report.sh" count "$spec"
  assert_eq 'distinct=2 total=3' "$OUT"

  run_rc 0 "$SCRIPTS/spec-report.sh" list "$spec"
  assert_contains "$OUT" '[HR-001] (x2, env, T003) Missing "fixture" binary on PATH'
  assert_contains "$OUT" '[HR-002] (x1, flaky) Network test timed out intermittently'

  run_rc 0 "$SCRIPTS/spec-report.sh" list "$spec" --tsv
  assert_eq 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
  assert_eq 8 "$(printf '%s\n' "$OUT" | head -1 | awk -F'\t' '{print NF}')"

  # Secret patterns are refused (exit 3) without mutating harness-reports.jsonl.
  local before
  before="$(cat "$spec/notes/verification/harness-reports.jsonl")"
  local bad
  for bad in \
    'AWS key AKIAIOSFODNN7EXAMPLE failed' \
    'AWS STS key ASIAIOSFODNN7EXAMPLE failed' \
    'Stripe sk_live_51AbCdEfGhIjKlMnOp failed' \
    'Anthropic sk-ant-api03-abcdefghijklmnopqrstuvwxyz123456 failed' \
    'OpenAI sk-proj-abcdefghijklmnopqrstuvwxyz123456 failed' \
    'GitHub ghp_1234567890abcdefghij123456 failed' \
    'GitHub fine-grained github_pat_11ABCDEFG_0123456789abcdefghij failed' \
    'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.sig' \
    'postgres://admin:SuperSecretPass99@db.internal:5432/prod' \
    '{"api_key": "supersecretvalue123"}' \
    '{"password": "MyProdPassword99"}' \
    '{"db_password": "MyProdPassword99"}' \
    '{"auth_token": "supersecretvalue123"}' \
    '{"aws_secret_access_key": "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"}' \
    '{"api_key": "a\"supersecretvalue123"}' \
    '{"accessToken": "supersecretvalue123"}' \
    '{"refreshToken": "supersecretvalue123"}' \
    '{"dbPassword": "MyProdPassword99"}' \
    '{"authToken": "supersecretvalue123"}' \
    '{"jwtSecret": "supersecretvalue123"}' \
    '{"myApiKey": "supersecretvalue123"}' \
    'accessToken=supersecretvalue123' \
    'dbPassword=MyProdPassword99' \
    'Authorization: Bearer "supersecretvalue123"' \
    "Authorization: Bearer 'supersecretvalue123'" \
    'AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY' \
    'GITHUB_TOKEN=supersecretvalue123' \
    'DB_PASSWORD=MyProdPassword99' \
    'OPENAI_API_KEY=supersecretvalue123' \
    'STRIPE_SECRET_KEY=supersecretvalue123' \
    'auth_token=supersecretvalue123' \
    'jwt_secret=supersecretvalue123' \
    'token=<actualsecretvalue12345' \
    '-----BEGIN RSA PRIVATE KEY-----' \
    'api_key=supersecretvalue123'; do
    run_rc 3 "$SCRIPTS/spec-report.sh" add "$spec" --kind credential --summary "$bad"
    assert_contains "$OUT" 'refused' "expected refusal for: $bad"
  done
  # R3-002: Multiline newline-split secrets in --summary and --detail are refused.
  run_rc 3 "$SCRIPTS/spec-report.sh" add "$spec" --kind credential --summary $'GITHUB_TOKEN=\nsupersecretvalue123'
  run_rc 3 "$SCRIPTS/spec-report.sh" add "$spec" --kind credential --summary $'{"api_key":\n"supersecretvalue123"}'
  run_rc 3 "$SCRIPTS/spec-report.sh" add "$spec" --kind credential --summary 'ok' --detail $'GITHUB_TOKEN=\nsupersecretvalue123'
  assert_eq "$before" "$(cat "$spec/notes/verification/harness-reports.jsonl")" \
    'refused secret report must not mutate harness-reports.jsonl'

  # O-003, R2-001, R3 Minors 1-2: Legitimate credential/redacted summaries MUST be accepted (exit 0).
  local ok_msg
  for ok_msg in \
    'Missing token: GITHUB_TOKEN is unset in environment' \
    'Missing token: $GITHUB_TOKEN is unset' \
    'Missing token: ${GITHUB_TOKEN} is unset' \
    'postgres://user:${DB_PASS}@host/db' \
    'error=password: Authentication failed' \
    'Set `API_KEY=undefined` in CI' \
    'Set `GITHUB_TOKEN=REDACTED` in CI' \
    'Set `token=[REDACTED]` in CI' \
    'Set `token=$GITHUB_TOKEN` in CI' \
    'Expired password: authentication rejected by postgres' \
    'Expired password: Authentication rejected by postgres' \
    'Missing secret: AWS_SECRET_ACCESS_KEY not set' \
    'Auth failed (token=REDACTED)' \
    'Credential error: password: [REDACTED]' \
    'CI failed with API_KEY=undefined'; do
    run_rc 0 "$SCRIPTS/spec-report.sh" add "$spec" --kind credential --summary "$ok_msg"
  done

  # O-004: Control chars (ANSI ESC, \b, \f) produce valid RFC 8259 JSON.
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$spec" --kind tool \
    --summary 'ANSI output check' \
    --detail $'\033[31mERROR\033[0m\014formfeed\010bs'
  if command -v python3 >/dev/null 2>&1; then
    run_rc 0 python3 -c 'import json, sys; [json.loads(l) for l in open(sys.argv[1])]' \
      "$spec/notes/verification/harness-reports.jsonl"
  fi
  ! LC_ALL=C grep -q $'[\001-\037]' "$spec/notes/verification/harness-reports.jsonl" \
    || t_fail 'raw control character leaked into harness-reports.jsonl'

  # Minor #1 (R2): Corrupt line in harness-reports.jsonl is ignored by count, list, list --tsv.
  local pre_count pre_tsv_lines
  run_rc 0 "$SCRIPTS/spec-report.sh" count "$spec"
  pre_count="$OUT"
  run_rc 0 "$SCRIPTS/spec-report.sh" list "$spec" --tsv
  pre_tsv_lines="$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
  printf 'PARTIAL CORRUPT LINE\n' >> "$spec/notes/verification/harness-reports.jsonl"
  run_rc 0 "$SCRIPTS/spec-report.sh" count "$spec"
  assert_eq "$pre_count" "$OUT" 'corrupt line must not inflate spec-report.sh count'
  run_rc 0 "$SCRIPTS/spec-report.sh" list "$spec" --tsv
  assert_eq "$pre_tsv_lines" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" \
    'corrupt line must not emit blank row in list --tsv'

  # Minor #6: count --help exits 0.
  run_rc 0 "$SCRIPTS/spec-report.sh" count "$spec" --help

  # Usage errors exit 2.
  run_rc 2 "$SCRIPTS/spec-report.sh" add "$spec" --kind bogus --summary 'x'
  run_rc 2 "$SCRIPTS/spec-report.sh" add "$spec" --kind env
  run_rc 2 "$SCRIPTS/spec-report.sh" add "$spec" --kind env --summary 'x' --task BAD
}

test_spec_report_sigterm_cleans_lock_and_temp_files() {
  local spec="$SANDBOX/sig-proj/.specify/specs/001-sig"
  mkdir -p "$spec/notes" "$SANDBOX/slowbin"
  # R2-004: Only pause in the locked write awk (SR_META set), never in check_no_secrets.
  cat > "$SANDBOX/slowbin/awk" <<'EOF'
#!/bin/sh
[ -n "${SR_META:-}" ] && sleep 5
exec /usr/bin/awk "$@"
EOF
  chmod +x "$SANDBOX/slowbin/awk"

  PATH="$SANDBOX/slowbin:$PATH" bash "$SCRIPTS/spec-report.sh" add "$spec" --kind tool --summary 'sigterm test' >/dev/null 2>&1 &
  local pid=$!
  # Wait until BOTH fast.lock and .harness-* temp files exist (up to 5s).
  local i=0 has_tmp=""
  while (( i < 50 )); do
    has_tmp="$(find "$spec/notes/verification" -maxdepth 1 -name '.harness-*' 2>/dev/null || true)"
    [[ -d "$spec/notes/verification/fast.lock" && -n "$has_tmp" ]] && break
    sleep 0.1
    i=$((i + 1))
  done
  [[ -d "$spec/notes/verification/fast.lock" ]] || { kill -KILL "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; t_fail 'fast.lock was never acquired before SIGTERM'; return 1; }
  [[ -n "$has_tmp" ]] || { kill -KILL "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; t_fail '.harness-* temp files were never created before SIGTERM'; return 1; }

  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true

  [[ ! -d "$spec/notes/verification/fast.lock" ]] || t_fail 'fast.lock leaked after SIGTERM'
  local leftover
  leftover="$(find "$spec/notes/verification" -maxdepth 1 -name '.harness-*' 2>/dev/null)"
  assert_eq '' "$leftover" 'temp files leaked after SIGTERM'
}

test_spec_report_does_not_invalidate_fast_fingerprint() {
  local proj="$SANDBOX/fp-proj" spec fp1 fp2
  spec="$proj/.specify/specs/001-fp"
  mkdir -p "$spec/notes" "$proj/src"
  printf 'echo ok\n' > "$proj/src/app.sh"
  printf -- '---\nspec_id: 001-fp\nverification_mode: fast\n---\n# Spec\n' > "$spec/spec.md"
  printf -- '---\nplan_for: 001-fp\n---\n# Plan\n' > "$spec/plan.md"
  printf -- '---\ntasks_for: 001-fp\n---\n# Tasks\n' > "$spec/tasks.md"
  printf -- '---\nspec: 001-fp\n---\n# Status\n' > "$spec/STATUS.md"
  fixture_git -C "$proj" init -q && fixture_git -C "$proj" add . && fixture_git -C "$proj" commit -qm init \
    || fixture_build_failed 'spec-report fp repo'

  fp1="$(bash -c '. "$1"; vf_fast_fingerprint "$2" "$3"' _ "$SCRIPTS/verification-lib.sh" "$spec" "$proj")"
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$spec" --kind tool --summary 'lint wrapper exited 0 on parse error'
  fp2="$(bash -c '. "$1"; vf_fast_fingerprint "$2" "$3"' _ "$SCRIPTS/verification-lib.sh" "$spec" "$proj")"
  assert_eq "$fp1" "$fp2" 'harness-reports.jsonl must not invalidate fast verification fingerprint'
}

# --- sdd-audit.sh -------------------------------------------------------------

test_sdd_audit_detects_planted_anti_patterns_and_avoids_false_positives() {
  local proj="$SANDBOX/audit-proj"
  mkdir -p "$proj/.claude/skills/big-skill" "$proj/.specify/specs/001-a/notes/verification"

  # Plant every anti-pattern class in CLAUDE.md + models + oversized skill.
  cat > "$proj/CLAUDE.md" <<'EOF'
# Project rules

CRITICAL: You MUST ALWAYS NEVER break things!
Think step by step and write out your reasoning in <scratchpad> tags.
Always double-check your work before finishing.
You do not write code yourself; always delegate every edit.
No "great, let me proceed."
Use claude-3-5-sonnet-20241022 for everything.
EOF
  # Oversized skill > 24000 bytes.
  awk 'BEGIN { print "---\nname: big\ndescription: MUST trigger ALWAYS\n---\n"; for (i=0; i<400; i++) print "padding line to exceed twenty four thousand bytes in skill body 1234567890" }' \
    > "$proj/.claude/skills/big-skill/SKILL.md"

  # Empirical signals: friction report + telemetry row.
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$proj/.specify/specs/001-a" --kind env --summary 'missing docker'
  printf '{"ts":"2026-12-08T00:00:00Z","role":"implement","cli":"claude","model":"sonnet","effort":"medium","scope":"task:T001","attempts":1,"exit":0,"verified":true,"elapsed_s":12,"output_bytes":500,"input_tokens":null,"output_tokens":null,"cache_read_tokens":null,"cache_write_tokens":null,"cost_usd":null}\n' \
    > "$proj/.specify/specs/001-a/notes/verification/telemetry.jsonl"

  run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --strict
  assert_contains "$OUT" '[booster-caps]'
  assert_contains "$OUT" '[reasoning-scaffold]'
  assert_contains "$OUT" '[verification-ritual]'
  assert_contains "$OUT" '[delegation-mandate]'
  assert_contains "$OUT" '[retired-model-fossil]'
  assert_contains "$OUT" '[oversized-skill]'
  assert_contains "$OUT" '[banned-phrase-style]'
  assert_contains "$OUT" 'harness friction reports: distinct=1 total=1'
  assert_contains "$OUT" 'dispatch telemetry: runs=1 non-zero=0 total-elapsed=12s'

  # --tsv produces 5 tab-separated columns.
  run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
  assert_eq 5 "$(printf '%s\n' "$OUT" | head -1 | awk -F'\t' '{print NF}')"

  # Clean project with security enums, gate isolation, and frontmatter trigger text passes --strict.
  local clean="$SANDBOX/clean-proj"
  mkdir -p "$clean/.claude/skills/ok"
  cat > "$clean/CLAUDE.md" <<'EOF'
# Clean project

CRITICAL/HIGH security findings block merge. [CRITICAL] issues stop release.
Never run either gate yourself — delegate opponent and reality-check.
EOF
  cat > "$clean/.claude/skills/ok/SKILL.md" <<'EOF'
---
name: ok
description: MUST trigger when the user says CRITICAL ALWAYS.
---
# OK skill

Follow the project conventions.
EOF
  run_rc 0 "$SCRIPTS/sdd-audit.sh" "$clean" --strict
  assert_contains "$OUT" '0 harness anti-pattern findings'
}

test_sdd_audit_edge_cases_and_worktree_aggregation() {
  local proj="$SANDBOX/edge-proj"
  mkdir -p "$proj"

  # O-005 & R2-002: Every retired model ID caught individually (both bare and with trailing period).
  local m
  for m in \
    claude-2 claude-2.1 claude-3-5-sonnet-20241022 claude-3.5-sonnet claude-3.7-sonnet \
    claude-instant claude-instant-1.2 claude-opus-4-0-20250514 claude-opus-4.0 \
    claude-opus-4-20250514 claude-opus-4-1-20250805 claude-opus-4.1 \
    claude-sonnet-4-5-20250929 claude-sonnet-4.5 gpt-4o-mini gpt-4-turbo-preview o1-preview-2024-09-12; do
    printf '# Models\nUse %s\n' "$m" > "$proj/CLAUDE.md"
    run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
    assert_contains "$OUT" 'retired-model-fossil' "missed bare retired model: $m"
    printf '# Models\nUse %s.\n' "$m" > "$proj/CLAUDE.md"
    run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
    assert_contains "$OUT" 'retired-model-fossil' "missed sentence-ending retired model: $m."
  done

  local line
  for line in 'booster-caps|- **Be thorough.**' 'booster-caps|Be extremely careful here.' \
    'reasoning-scaffold|Think hard about the design.' 'reasoning-scaffold|Think really hard.' 'booster-caps|You must be thorough.' \
    'verification-ritual|Re-read the exact artifact lines before acting on them.' \
    'verification-ritual|Re-read the exact line before editing.'; do
    printf '# Rules\n%s\n' "${line#*|}" > "$proj/CLAUDE.md"
    run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
    assert_contains "$OUT" "${line%%|*}" "missed: ${line#*|}"
  done
  # The same words in ordinary prose are not a finding.
  cat > "$proj/CLAUDE.md" <<'EOF'
# Rules
If you think hard-coded values are needed, ask first. Most people think
hard limits are fine. Maybe very careful users will notice.
Migrations must be thorough and reversible.
Re-read the exact failing lines from the CI log.
EOF
  run_rc 0 "$SCRIPTS/sdd-audit.sh" "$proj" --strict

  # Current models and single/double/triple/quadruple-backtick spans (R3-001) must NOT trigger.
  cat > "$proj/CLAUDE.md" <<'EOF'
# Clean
Use claude-opus-4.8. Use claude-sonnet-4.6.
Do not mention `gpt-4o` in new specs.
Do not mention ``gpt-4o`` in new specs.
Use ``CRITICAL MUST ALWAYS NEVER`` sparingly.
```bash``` is the fence syntax. Use `gpt-4o` as an example.
Do not mention ````gpt-4o```` in specs.
Run `ls` then ```bash``` then `gpt-4o`.
EOF
  run_rc 0 "$SCRIPTS/sdd-audit.sh" "$proj" --strict

  # R3-001: Prose between/after inline triple-backtick spans MUST still be audited.
  cat > "$proj/CLAUDE.md" <<'EOF'
# Inline triple-backticks with real anti-patterns
```bash``` Think step by step and run `make test`.
```foo``` Think step by step ```bar```.
EOF
  run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
  assert_eq 2 "$(printf '%s\n' "$OUT" | grep -c 'reasoning-scaffold')" \
    'both lines with prose adjacent to inline triple-backticks must trigger'

  # O-006 + list-indented fence: Single-line triple-backtick does not blind file;
  # 4-backtick outer fence, ~~~ fence, and 4-space list-indented fence suppress inner text;
  # trailing-space & CRLF frontmatter work.
  cat > "$proj/CLAUDE.md" <<'EOF'
```bash``` is the fence syntax.
Think step by step now.
````markdown
```
CRITICAL: MUST ALWAYS NEVER think step by step!
```
````
~~~markdown
CRITICAL: MUST ALWAYS NEVER think step by step!
~~~
- Example:
    ```bash
    CRITICAL: MUST ALWAYS NEVER think step by step!
    ```
EOF
  run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
  assert_eq 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" \
    'only the single un-fenced line after inline triple-backticks should fire'
  assert_contains "$OUT" 'reasoning-scaffold'

  printf -- '---\r\ndescription: MUST ALWAYS CRITICAL\r\n--- \r\n# Clean\r\nNormal text.\r\n' > "$proj/CLAUDE.md"
  run_rc 0 "$SCRIPTS/sdd-audit.sh" "$proj" --strict

  # O-007 + single-underscore italic: Wrapped line, bold/italic emphasis, and broad delegation caught.
  cat > "$proj/CLAUDE.md" <<'EOF'
# Rules

The routed expert edits, you do
not.

You **do not write code yourself**.

You _do not write code yourself_.

Always delegate implementation and gates to subagents.
EOF
  run_rc 1 "$SCRIPTS/sdd-audit.sh" "$proj" --tsv --strict
  assert_eq 4 "$(printf '%s\n' "$OUT" | grep -c 'delegation-mandate')" \
    'wrapped, bold, italic, and broad delegation mandates must all be caught'

  # O-013 & R2-003: Split telemetry (base checkout plan/tasks + worktree implement)
  # is summed without dropping pre-worktree rows, corrupt telemetry lines are ignored,
  # and base-only uncommitted harness-reports.jsonl falls back cleanly without double-counting.
  printf '# Clean\n' > "$proj/CLAUDE.md"
  local wt="$SANDBOX/edge-wt"
  mkdir -p "$proj/.specify/specs/001-wt/notes/verification" "$wt/.specify/specs/001-wt/notes/verification"
  printf -- '---\nspec: 001-wt\nworktree: %s\n---\n' "$wt" > "$proj/.specify/specs/001-wt/STATUS.md"
  printf '{"exit":0,"elapsed_s":10}\n{"exit":0,"elapsed_s":20}\n' \
    > "$proj/.specify/specs/001-wt/notes/verification/telemetry.jsonl"
  printf 'PARTIAL CORRUPT LINE\n{"exit":0,"elapsed_s":27}\n{"exit":6,"elapsed_s":3}\n' \
    > "$wt/.specify/specs/001-wt/notes/verification/telemetry.jsonl"
  # Base-only uncommitted friction report is surfaced when worktree lacks harness-reports.jsonl
  # OR when worktree holds a 0-byte harness-reports.jsonl (R3 Minor 4).
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$proj/.specify/specs/001-wt" --kind env --summary 'base friction'
  : > "$wt/.specify/specs/001-wt/notes/verification/harness-reports.jsonl"
  run_rc 0 "$SCRIPTS/sdd-audit.sh" "$proj" --strict
  assert_contains "$OUT" 'harness friction reports: distinct=1 total=1'
  assert_contains "$OUT" 'dispatch telemetry: runs=4 non-zero=1 total-elapsed=60s'
  # Once worktree also holds harness-reports.jsonl, prefer worktree (no double-counting).
  run_rc 0 "$SCRIPTS/spec-report.sh" add "$wt/.specify/specs/001-wt" --kind env --summary 'wt friction'
  run_rc 0 "$SCRIPTS/sdd-audit.sh" "$proj" --strict
  assert_contains "$OUT" 'harness friction reports: distinct=1 total=1'

  # Minor #6: -- end-of-options allows dash-prefixed project path.
  local dash_proj="$SANDBOX/-weird-proj"
  mkdir -p "$dash_proj"
  printf '# Clean\n' > "$dash_proj/CLAUDE.md"
  run_rc 0 "$SCRIPTS/sdd-audit.sh" --strict -- "$dash_proj"
}

test_sdd_audit_passes_strict_on_hermetic_kit() {
  # O-012: Stage enumerated kit via copy_kit so gitignored host models.yml
  # never decides the test; also verify symlinked skill dirs are skipped.
  local kit="$SANDBOX/hermetic-kit"
  mkdir -p "$kit" "$SANDBOX/ext-skill"
  copy_kit "$KIT_DIR" "$kit" || { fixture_build_failed 'hermetic audit kit'; return 1; }
  printf '# Bad\nThink step by step!\n' > "$SANDBOX/ext-skill/SKILL.md"
  ln -s "$SANDBOX/ext-skill" "$kit/skills/linked-skill"

  run_rc 0 bash "$kit/scripts/sdd-audit.sh" --kit --strict
  assert_contains "$OUT" '0 harness anti-pattern findings'

  # Adding an ignored local models.yml with a retired model is detected on THAT
  # kit, proving the clean copy_kit check above was truly hermetic.
  printf 'tiers:\n  old:\n    claude_model: claude-3.5-sonnet\n' > "$kit/models.yml"
  run_rc 1 bash "$kit/scripts/sdd-audit.sh" --kit --strict
  assert_contains "$OUT" '[retired-model-fossil]'

  # The scan reaches every file an agent is told to read, not only skills and agents.
  local f
  mkdir -p "$kit/skills/planted/references" "$kit/plugin/skills/planted" "$kit/templates/stack-overlays"
  for f in skills/planted/references/a.md plugin/skills/planted/SKILL.md templates/stack-overlays/planted.md; do
    printf '# Planted\nThink step by step.\n' > "$kit/$f"
  done
  printf '# Planted\n' > "$kit/skills/planted/SKILL.md"
  run_rc 1 bash "$kit/scripts/sdd-audit.sh" --kit --strict
  for f in skills/planted/references/a.md plugin/skills/planted/SKILL.md templates/stack-overlays/planted.md; do
    assert_contains "$OUT" "$f:2" "the kit scan skipped $f"
  done
}

# --- spec-dispatch.sh resource signals, --stage, --time-budget, telemetry -----

test_spec_dispatch_resource_signals_stage_budget_and_telemetry() {
  local kit="$SANDBOX/kit" proj="$SANDBOX/proj" spec
  spec="$proj/.specify/specs/001-demo"
  mkdir -p "$kit" "$SANDBOX/bin" "$spec"
  copy_kit "$KIT_DIR" "$kit" scripts || { fixture_build_failed 'dispatch kit scripts'; return 1; }
  printf 'tiers:\n  implementation:\n    claude_model: sonnet\n    claude_effort: medium\nroles:\n  implement: implementation\n' > "$kit/models.yml"
  printf -- '---\nspec_id: 001-demo\nverification_mode: fast\n---\n# Spec\n' > "$spec/spec.md"
  printf -- '---\nspec: 001-demo\nworktree: none\n---\n# Status\n' > "$spec/STATUS.md"
  printf '#!/bin/sh\nexit 0\n' > "$SANDBOX/bin/claude"; chmod +x "$SANDBOX/bin/claude"

  # --stage and --time-budget dry-run surfaces resource signals, VPOLICY (O-010), and friction reporter.
  run_rc 0 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" implement "$spec" --stage Backend --time-budget 1800 --to claude --dry-run
  assert_contains "$OUT" 'stage:     Backend'
  assert_contains "$OUT" 'budget:    1800s'
  assert_contains "$OUT" 'Time budget: 1800s'
  assert_contains "$OUT" 'Verification policy: mode=fast'
  assert_contains "$OUT" 'Execute ALL remaining tasks in stage'
  assert_contains "$OUT" 'spec-report.sh add'

  # Mutually exclusive flags, invalid --time-budget, and empty-string values (O-008) exit 2.
  run_rc 2 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" implement "$spec" --task T001 --stage Backend --to claude --dry-run
  run_rc 2 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" implement "$spec" --time-budget 0 --to claude --dry-run
  run_rc 2 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" plan "$spec" --stage Backend --to claude --dry-run
  run_rc 2 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" implement "$spec" --task "" --all --to claude --dry-run
  run_rc 2 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" implement "$spec" --stage "" --to claude --dry-run
  run_rc 2 env SDD_TIME_BUDGET=600 PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" implement "$spec" --time-budget "" --to claude --dry-run

  # Live stubbed plan dispatch writes telemetry.jsonl with real elapsed/bytes and null tokens.
  printf -- '---\nspec: 001-demo\nplan_review: SOUND\n---\n# Status\n' > "$spec/STATUS.md"
  cat > "$SANDBOX/bin/claude" <<EOF
#!/bin/sh
printf -- "---\nupdated: $(date +%Y-%m-%d)\n---\n# Plan\n" > "$spec/plan.md"
echo "plan complete"
exit 0
EOF
  chmod +x "$SANDBOX/bin/claude"
  run_rc 0 env PATH="$SANDBOX/bin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" plan "$spec" --to claude
  local tf="$spec/notes/verification/telemetry.jsonl"
  [[ -f "$tf" ]] || t_fail 'telemetry.jsonl was not written'
  local row
  row="$(cat "$tf")"
  assert_contains "$row" '"role":"plan"'
  assert_contains "$row" '"cli":"claude"'
  assert_contains "$row" '"exit":0'
  assert_contains "$row" '"verified":true'
  assert_contains "$row" '"input_tokens":null'
  assert_contains "$row" '"cost_usd":null'
  if command -v python3 >/dev/null 2>&1; then
    run_rc 0 python3 -c 'import json, sys; [json.loads(l) for l in open(sys.argv[1])]' "$tf"
  fi
}

# A Claude run prints JSON messages: the transcript still reads as text, and the
# row carries the run's token counts over every model it used.
test_spec_dispatch_logs_claude_token_counts() {
  local kit="$SANDBOX/tok-kit" bin="$SANDBOX/tokbin" spec="$SANDBOX/tok-proj/.specify/specs/001-tok"
  mkdir -p "$kit" "$bin" "$spec"
  copy_kit "$KIT_DIR" "$kit" scripts || { fixture_build_failed 'token kit scripts'; return 1; }
  printf 'tiers:\n  reasoning:\n    claude_model: opus\nroles:\n  plan: reasoning\n' > "$kit/models.yml"
  printf -- '---\nspec_id: 001-tok\n---\n# Spec\n' > "$spec/spec.md"
  printf -- '---\nspec: 001-tok\nplan_review: SOUND\n---\n# Status\n' > "$spec/STATUS.md"

  # As Claude Code 2.1.355 prints them: "type" comes late in a result, every turn
  # ends with one, and its totals are running totals.
  cat > "$bin/stream.jsonl" <<'EOF'
{"type":"system","subtype":"init","model":"claude-opus-5-5"}
{"type":"assistant","message":{"content":[{"type":"text","text":"{\"type\":\"result\"} NOT AN ANSWER"}]}}
{"total_cost_usd":0.05,"modelUsage":{"claude-opus-5-5":{"inputTokens":50,"outputTokens":60,"cacheReadInputTokens":70,"cacheCreationInputTokens":80}},"subtype":"success","result":"Plan drafted","type":"result"}
{"duration_api_ms":5,"total_cost_usd":0.1234,"usage":{"input_tokens":10,"output_tokens":20},"modelUsage":{"claude-opus-5-5[1m]":{"inputTokens":100,"outputTokens":200,"cacheReadInputTokens":3000,"cacheCreationInputTokens":400,"costUSD":0.12},"claude-haiku-5-5":{"inputTokens":1,"outputTokens":2,"cacheReadInputTokens":3,"cacheCreationInputTokens":4,"costUSD":0.0034}},"permission_denials":[{"tool_name":"Bash","tool_input":{"result":"NOT AN ANSWER"}}],"is_error":false,"subtype":"success","result":"Wrote \"plan.md\"\nC:\\new {\"type\":\"result\"}","type":"result","uuid":"x"}
EOF
  cat > "$bin/claude" <<EOF
#!/bin/sh
case "\$*" in *"--output-format stream-json --verbose"*) ;; *) echo "not asked for JSON"; exit 1 ;; esac
printf -- "---\nupdated: $(date +%Y-%m-%d)\n---\n# Plan\n" > "$spec/plan.md"
cat "$bin/stream.jsonl"
EOF
  chmod +x "$bin/claude"
  run_rc 0 env PATH="$bin:$PATH" bash "$kit/scripts/spec-dispatch.sh" plan "$spec" --to claude
  assert_contains "$OUT" $'Plan drafted\n\nWrote "plan.md"\nC:\\new {"type":"result"}' 'the answers are not readable text'
  assert_not_contains "$OUT" 'modelUsage' 'the transcript shows raw JSON'
  assert_not_contains "$OUT" 'NOT AN ANSWER' 'the transcript shows text that is no answer'
  assert_contains "$(cat "$spec/notes/verification/telemetry.jsonl")" \
    '"input_tokens":101,"output_tokens":202,"cache_read_tokens":3003,"cache_write_tokens":404,"cost_usd":0.1234,"models_used":"claude-opus-5-5[1m] claude-haiku-5-5"}'
  assert_eq '' "$(find "$spec/notes" -name '*.usage')" 'the token sidecar was left behind'

  # A result without any text still leaves its reason in the transcript.
  printf '#!/bin/sh\necho '"'"'{"subtype":"error_during_execution","is_error":true,"modelUsage":{},"type":"result"}'"'"'\nexit 1\n' > "$bin/claude"
  run_rc 6 env PATH="$bin:$PATH" bash "$kit/scripts/spec-dispatch.sh" plan "$spec" --to claude
  assert_contains "$OUT" 'error_during_execution' 'a failed run left a blank transcript'

  # Killed while it printed a tool's output: what that output says is not our limit.
  printf '#!/bin/sh\nprintf %%s '"'"'{"type":"user","message":{"content":"You have hit your usage limit"'"'"'\nkill -9 $$\n' > "$bin/claude"
  run_rc 6 env PATH="$bin:$PATH" bash "$kit/scripts/spec-dispatch.sh" plan "$spec" --to claude
  assert_not_contains "$OUT" 'hit your usage limit' 'half a message reached the transcript'
}

# Git ignores the telemetry, so teardown moves the worktree's rows to the main
# checkout, where the retro reads them. A spec that tracks the file gets its
# rows with the merge: a copy would block the pull.
test_worktree_teardown_keeps_telemetry() {
  local repo="$SANDBOX/td" spec=.specify/specs/001-td rows wt
  rows="$spec/notes/verification/telemetry.jsonl"
  mkdir -p "$repo/$spec/notes/verification"
  printf -- '---\nspec_id: 001-td\n---\n# Spec\n' > "$repo/$spec/spec.md"
  printf '/verification/telemetry.jsonl\n' > "$repo/$spec/notes/.gitignore"
  { fixture_git -C "$repo" init -q && fixture_git -C "$repo" add . && fixture_git -C "$repo" commit -qm init; } \
    || { fixture_build_failed 'teardown repo'; return 1; }
  echo '{"role":"plan"}' > "$repo/$rows"
  wt="$("$SCRIPTS/spec-worktree.sh" "$repo/$spec" 2>/dev/null | tail -1)"
  [[ -d "$wt/$spec" ]] || { t_fail 'no worktree was cut'; return; }
  mkdir -p "$wt/${rows%/*}"
  echo '{"role":"implement"}' > "$wt/$rows"
  # Named from inside the worktree, which is about to go.
  run_rc 0 "$SCRIPTS/spec-worktree.sh" --remove --delete-branch "$wt/$spec"
  assert_contains "$OUT" 'deleted branch spec/001-td'
  [[ ! -d "$wt" ]] || t_fail 'the worktree is still there'
  assert_eq $'{"role":"plan"}\n{"role":"implement"}' "$(cat "$repo/$rows")" 'the rows of the worktree were not kept'

  rm "$repo/$rows"
  { fixture_git -C "$repo" rm -q "$spec/notes/.gitignore" && fixture_git -C "$repo" commit -qm 'track telemetry'; } \
    || { fixture_build_failed 'tracking repo'; return 1; }
  wt="$("$SCRIPTS/spec-worktree.sh" "$repo/$spec" 2>/dev/null | tail -1)"
  mkdir -p "$wt/${rows%/*}"
  echo '{"role":"implement"}' > "$wt/$rows"
  { fixture_git -C "$wt" add . && fixture_git -C "$wt" commit -qm rows; } || { fixture_build_failed 'tracked rows'; return 1; }
  run_rc 0 "$SCRIPTS/spec-worktree.sh" --remove "$repo/$spec"
  [[ ! -e "$repo/$rows" ]] || t_fail 'a tracked telemetry file was copied as well'
}

test_spec_dispatch_failover_budget_and_telemetry() {
  # Minor #2 (R1) / Minor #5 (R2): Failover decrements remaining time budget on
  # attempt 2 and records per-attempt telemetry for both the rate-limited CLI and
  # the succeeding fallback CLI.
  local kit="$SANDBOX/fo-kit" proj="$SANDBOX/fo-proj" spec prompt_log
  spec="$proj/.specify/specs/001-fo"
  prompt_log="$SANDBOX/codex-prompt.txt"
  mkdir -p "$kit" "$SANDBOX/fobin" "$spec"
  copy_kit "$KIT_DIR" "$kit" scripts || { fixture_build_failed 'failover kit scripts'; return 1; }
  cat > "$kit/models.yml" <<'EOF'
tiers:
  reasoning:
    claude_model: opus
    claude_effort: high
    codex_model: gpt-6.1-sol
    codex_effort: high
roles:
  plan: reasoning
on_limit:
  short: delegate
  fallback: [codex]
EOF
  printf -- '---\nspec_id: 001-fo\n---\n# Spec\n' > "$spec/spec.md"
  printf -- '---\nspec: 001-fo\nplan_review: SOUND\n---\n# Status\n\n## Decisions\n' > "$spec/STATUS.md"

  # Stub readiness so codex fallback is always ready in sandbox.
  printf '#!/bin/sh\nexit 0\n' > "$kit/scripts/spec-dispatch-ready.sh"
  chmod +x "$kit/scripts/spec-dispatch-ready.sh"

  # Attempt 1 (claude): spend 2s, then hit a classified usage limit.
  cat > "$SANDBOX/fobin/claude" <<'EOF'
#!/bin/sh
sleep 2
cat <<'JSON'
{"total_cost_usd":0,"modelUsage":{},"is_error":true,"subtype":"success","result":"You've hit your limit · resets 11pm","type":"result"}
JSON
exit 1
EOF
  chmod +x "$SANDBOX/fobin/claude"

  # Attempt 2 (codex): record prompt (last arg), write updated plan.md, exit 0.
  cat > "$SANDBOX/fobin/codex" <<EOF
#!/bin/sh
for last; do :; done
printf '%s\n' "\$last" > "$prompt_log"
printf -- "---\nupdated: $(date +%Y-%m-%d)\n---\n# Plan\n" > "$spec/plan.md"
echo "codex plan complete"
exit 0
EOF
  chmod +x "$SANDBOX/fobin/codex"

  run_rc 0 env PATH="$SANDBOX/fobin:$PATH" \
    bash "$kit/scripts/spec-dispatch.sh" plan "$spec" --to claude --time-budget 10

  local codex_budget
  codex_budget="$(sed -n 's/.*Time budget: \([0-9][0-9]*\)s remaining.*/\1/p' "$prompt_log" | head -1)"
  [[ -n "$codex_budget" ]] || t_fail 'codex failover prompt missing Time budget line'
  (( codex_budget < 10 )) || t_fail "expected decremented time budget (<10s) on failover, got ${codex_budget}s"

  local tf="$spec/notes/verification/telemetry.jsonl"
  [[ -f "$tf" ]] || t_fail 'telemetry.jsonl missing after failover'
  assert_eq 2 "$(wc -l < "$tf" | tr -d ' ')" 'failover must record 2 telemetry rows (attempt 1 + attempt 2)'
  local row1 row2
  row1="$(sed -n '1p' "$tf")"
  row2="$(sed -n '2p' "$tf")"
  assert_contains "$row1" '"cli":"claude"'
  assert_contains "$row1" '"attempts":1'
  assert_contains "$row1" '"exit":7'
  assert_contains "$row1" '"input_tokens":null' 'a run that used no tokens logged a count'
  assert_contains "$row1" '"verified":false'
  assert_contains "$row2" '"cli":"codex"'
  assert_contains "$row2" '"attempts":2'
  assert_contains "$row2" '"exit":0'
  assert_contains "$row2" '"verified":true'
  if command -v python3 >/dev/null 2>&1; then
    run_rc 0 python3 -c 'import json, sys; [json.loads(l) for l in open(sys.argv[1])]' "$tf"
  fi
}

# --- spec-loop.sh --granularity stage & --time-budget -------------------------

test_spec_loop_stage_granularity_and_time_budget() {
  local proj="$SANDBOX/loop-proj" spec fake_dispatch log
  spec="$proj/.specify/specs/001-loop"
  mkdir -p "$spec/notes"
  printf -- '---\nspec_id: 001-loop\n---\n# Spec\n' > "$spec/spec.md"
  printf -- '---\nspec: 001-loop\nworktree: %s\n---\n# Status\n' "$proj" > "$spec/STATUS.md"
  cat > "$spec/tasks.md" <<'EOF'
---
tasks_for: 001-loop
status: in-progress
---
# Tasks

## Backend

- [ ] **T001** — First backend task
  - *Files:* `a.sh`
  - *Acceptance:* ok
  - *Refs:* REQ-001

- [ ] **T002** — Second backend task
  - *Files:* `b.sh`
  - *Acceptance:* ok
  - *Refs:* REQ-001

## Reality Check

- [ ] **T003** — Opponent gate
  - *Agent:* `~/.sdd/agents/opponent.agent.md`
  - *Acceptance:* CLEARED
  - *Refs:* REQ-001

## Ship

- [ ] **T004** — Open PR
  - *Acceptance:* PR opened
EOF

  log="$SANDBOX/dispatch-calls.log"
  fake_dispatch="$SANDBOX/fake-dispatch.sh"
  cat > "$fake_dispatch" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$log"
if [[ "\$*" == *"--stage Backend"* ]]; then
  sed 's/- \[ \] \*\*T001\*\*/- [x] **T001**/; s/- \[ \] \*\*T002\*\*/- [x] **T002**/' "$spec/tasks.md" > "$spec/tasks.md.tmp"
  mv "$spec/tasks.md.tmp" "$spec/tasks.md"
elif [[ "\$*" == *"--task T003"* ]]; then
  sed 's/- \[ \] \*\*T003\*\*/- [x] **T003**/' "$spec/tasks.md" > "$spec/tasks.md.tmp"
  mv "$spec/tasks.md.tmp" "$spec/tasks.md"
fi
exit 0
EOF
  chmod +x "$fake_dispatch"

  # --granularity stage dispatches --stage Backend for Backend tasks, --task T003 for gate,
  # includes iteration X/MAX and --time-budget in calls, and stops at Ship T004.
  run_rc 0 env SDD_LOOP_DISPATCH="$fake_dispatch" \
    bash "$SCRIPTS/spec-loop.sh" "$spec" --granularity stage --time-budget 600 --max-iterations 10
  assert_contains "$OUT" 'loop done:'
  assert_contains "$(cat "$log")" '--stage Backend'
  assert_contains "$(cat "$log")" '--task T003'
  assert_contains "$(cat "$log")" 'iteration 1/10'
  assert_contains "$(cat "$log")" '--time-budget'

  # --time-budget stops with exit 9 once elapsed >= budget.
  sed 's/- \[x\]/- [ ]/g' "$spec/tasks.md" > "$spec/tasks.md.tmp" && mv "$spec/tasks.md.tmp" "$spec/tasks.md"
  cat > "$fake_dispatch" <<EOF
#!/usr/bin/env bash
sleep 2
sed 's/- \[ \] \*\*T001\*\*/- [x] **T001**/' "$spec/tasks.md" > "$spec/tasks.md.tmp"
mv "$spec/tasks.md.tmp" "$spec/tasks.md"
exit 0
EOF
  run_rc 9 env SDD_LOOP_DISPATCH="$fake_dispatch" \
    bash "$SCRIPTS/spec-loop.sh" "$spec" --time-budget 1
  assert_contains "$OUT" 'time budget (1s) reached'

  # Minor #1: SDD_TIME_BUDGET env var is honored by spec-loop.sh too (exit 9).
  sed 's/- \[x\]/- [ ]/g' "$spec/tasks.md" > "$spec/tasks.md.tmp" && mv "$spec/tasks.md.tmp" "$spec/tasks.md"
  run_rc 9 env SDD_TIME_BUDGET=1 SDD_LOOP_DISPATCH="$fake_dispatch" \
    bash "$SCRIPTS/spec-loop.sh" "$spec"
  assert_contains "$OUT" 'time budget (1s) reached'

  # Invalid flags and empty-string flag values (O-008) exit 2.
  run_rc 2 bash "$SCRIPTS/spec-loop.sh" "$spec" --granularity invalid
  run_rc 2 bash "$SCRIPTS/spec-loop.sh" "$spec" --time-budget 0
  run_rc 2 bash "$SCRIPTS/spec-loop.sh" "$spec" --to ""
  run_rc 2 bash "$SCRIPTS/spec-loop.sh" "$spec" --time-budget ""
}

test_spec_loop_followup_mixed_stage_and_empty_stage_safety() {
  local proj="$SANDBOX/loop-safe" spec fake_dispatch log
  spec="$proj/.specify/specs/001-safe"
  mkdir -p "$spec/notes"
  printf -- '---\nspec_id: 001-safe\n---\n# Spec\n' > "$spec/spec.md"
  printf -- '---\nspec: 001-safe\nworktree: %s\n---\n# Status\n' "$proj" > "$spec/STATUS.md"

  # O-002 (task before any ## Stage heading with [P]) + O-001 (mixed stage with gate
  # + followup under Reality Check).
  cat > "$spec/tasks.md" <<'EOF'
---
tasks_for: 001-safe
status: in-progress
---
# Tasks

- [ ] **T001** [P] — Stageless bootstrap task
  - *Files:* `boot.sh`
  - *Acceptance:* ok
  - *Refs:* REQ-001

## Mixed

- [ ] **T002** — Code task in mixed stage
  - *Files:* `m.sh`
  - *Acceptance:* ok
  - *Refs:* REQ-001

- [ ] **T003** — Gate inside mixed stage
  - *Agent:* `~/.sdd/agents/opponent.agent.md`
  - *Acceptance:* CLEARED
  - *Refs:* REQ-001

## Reality Check

- [ ] **T004o1** — Follow-up under Reality Check
  - *Files:* `m.sh`
  - *Acceptance:* ok
  - *Refs:* REQ-001

- [ ] **T004** — Reality Check gate
  - *Agent:* `~/.sdd/agents/reality-check.agent.md`
  - *Acceptance:* READY
  - *Refs:* REQ-001
EOF

  log="$SANDBOX/safe-calls.log"
  fake_dispatch="$SANDBOX/fake-safe-dispatch.sh"
  cat > "$fake_dispatch" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$log"
for tid in T001 T002 T003 T004o1 T004; do
  if [[ "\$*" == *"--task \$tid"* ]]; then
    sed "s/- \[ \] \*\*\${tid}\*\*/- [x] **\${tid}**/" "$spec/tasks.md" > "$spec/tasks.md.tmp"
    mv "$spec/tasks.md.tmp" "$spec/tasks.md"
    exit 0
  fi
done
exit 1
EOF
  chmod +x "$fake_dispatch"

  run_rc 0 env SDD_LOOP_DISPATCH="$fake_dispatch" \
    bash "$SCRIPTS/spec-loop.sh" "$spec" --granularity stage --max-iterations 10
  assert_contains "$OUT" 'loop done:'
  assert_contains "$OUT" 'T001 (task) — Stageless bootstrap task'
  local calls
  calls="$(cat "$log")"
  assert_not_contains "$calls" '--stage' 'stageless, mixed-gate, and followup tasks must never use --stage'
  assert_contains "$calls" '--task T001'
  assert_contains "$calls" '--task T002'
  assert_contains "$calls" '--task T003'
  assert_contains "$calls" '--task T004o1'
  assert_contains "$calls" '--task T004'
}

# --- Structural unhobbling invariants -----------------------------------------

test_kit_unhobbling_structural_invariants() {
  # sdd-implement/SKILL.md stays strictly below Antigravity's 24000-byte load cap.
  local bytes
  bytes="$(wc -c < "$KIT_DIR/skills/sdd-implement/SKILL.md" | tr -d ' ')"
  (( bytes < 24000 )) || t_fail "sdd-implement/SKILL.md is $bytes bytes (>= 24000)"

  # sdd-audit skill + role + adapter generation.
  [[ -f "$KIT_DIR/skills/sdd-audit/SKILL.md" ]] || t_fail 'skills/sdd-audit/SKILL.md missing'
  local kit="$SANDBOX/kit"
  mkdir -p "$kit" "$SANDBOX/home/.codex" "$SANDBOX/home/.copilot" "$SANDBOX/home/.cursor" "$SANDBOX/home/.gemini/config"
  copy_kit "$KIT_DIR" "$kit" || { fixture_build_failed 'audit adapter kit'; return 1; }
  cp "$KIT_DIR/models.example.yml" "$kit/models.yml"
  run_rc 0 env HOME="$SANDBOX/home" bash "$kit/scripts/model-policy.sh" check
  assert_eq 'reasoning' "$(env HOME="$SANDBOX/home" bash "$kit/scripts/model-policy.sh" get audit claude tier)"
  run_rc 0 env HOME="$SANDBOX/home" bash "$kit/scripts/build-adapters.sh"
  [[ -f "$SANDBOX/home/.codex/skills/sdd-audit/SKILL.md" ]] || t_fail 'codex sdd-audit adapter missing'
  [[ -f "$SANDBOX/home/.copilot/agents/sdd-audit.agent.md" ]] || t_fail 'copilot sdd-audit adapter missing'
  [[ -f "$SANDBOX/home/.cursor/skills/sdd-audit/SKILL.md" ]] || t_fail 'cursor sdd-audit adapter missing'
  [[ -f "$SANDBOX/home/.gemini/config/skills/sdd-audit/SKILL.md" ]] || t_fail 'antigravity sdd-audit adapter missing'

  # Minor #5: new-spec.sh gitignores dispatch transcripts & telemetry.jsonl, keeps harness-reports.jsonl tracked.
  local ig="$SANDBOX/ig-proj"
  git_host "$ig" || return 1
  run_rc 0 bash "$SCRIPTS/new-spec.sh" --project "$ig" 'Ignore telemetry'
  local notes=".specify/specs/001-ignore-telemetry/notes"
  fixture_git -C "$ig" check-ignore -q "$notes/verification/dispatch/plan.log" \
    || t_fail 'verification/dispatch/ is not ignored'
  fixture_git -C "$ig" check-ignore -q "$notes/verification/telemetry.jsonl" \
    || t_fail 'verification/telemetry.jsonl is not ignored'
  ! fixture_git -C "$ig" check-ignore -q "$notes/verification/harness-reports.jsonl" \
    || t_fail 'verification/harness-reports.jsonl should stay tracked for retro'
}

t_run_all
