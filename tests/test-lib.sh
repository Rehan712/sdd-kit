#!/usr/bin/env bash
# test-lib.sh — unit tests for scripts/lib.sh (frontmatter, YAML, registry).

. "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"
. "$SCRIPTS/lib.sh"

# --- frontmatter ---------------------------------------------------------------

test_fm_get_reads_only_the_fence() {
  cat > "$SANDBOX/f.md" <<'EOF'
---
phase: tasks
branch: spec/001-foo  # set by spec-worktree.sh
pr: "https://github.com/x/y/pull/1"
owner: '#partner-team on Slack'
---
# Body

phase: shipped
EOF
  assert_eq "tasks" "$(fm_get "$SANDBOX/f.md" phase)" "plain scalar"
  assert_eq "spec/001-foo" "$(fm_get "$SANDBOX/f.md" branch)" "inline comment stripped"
  assert_eq "https://github.com/x/y/pull/1" "$(fm_get "$SANDBOX/f.md" pr)" "double quotes stripped"
  assert_eq "#partner-team on Slack" "$(fm_get "$SANDBOX/f.md" owner)" "# inside quotes is data"
  assert_eq "" "$(fm_get "$SANDBOX/f.md" missing)" "missing key is empty"
}

test_fm_get_no_frontmatter_is_empty() {
  printf '# Just a doc\n\nphase: tasks\n' > "$SANDBOX/f.md"
  assert_eq "" "$(frontmatter_block "$SANDBOX/f.md")" "no fence -> empty block"
  assert_eq "" "$(fm_get "$SANDBOX/f.md" phase)" "body keys are never state"
}

test_fm_list_inline_and_block() {
  cat > "$SANDBOX/f.md" <<'EOF'
---
repos: [alpha, beta]
tags:
  - "one"
  - two   # comment
---
EOF
  assert_eq "alpha beta" "$(fm_list "$SANDBOX/f.md" repos)" "inline list"
  assert_eq "one two" "$(fm_list "$SANDBOX/f.md" tags)" "block list, quotes/comments stripped"
}

test_fm_set_replaces_and_keeps_inline_comment() {
  cat > "$SANDBOX/f.md" <<'EOF'
---
phase: tasks
branch: none  # set by spec-worktree.sh
---
body
EOF
  fm_set "$SANDBOX/f.md" branch "spec/001-foo" || t_fail "fm_set exited nonzero"
  assert_eq "spec/001-foo" "$(fm_get "$SANDBOX/f.md" branch)" "value replaced"
  assert_contains "$(cat "$SANDBOX/f.md")" "branch: spec/001-foo  # set by spec-worktree.sh" "comment preserved"
}

test_fm_set_appends_missing_key_inside_fence() {
  printf -- '---\nphase: tasks\n---\nbody\n' > "$SANDBOX/f.md"
  fm_set "$SANDBOX/f.md" pr "https://example.com/pull/2" || t_fail "fm_set exited nonzero"
  assert_eq "https://example.com/pull/2" "$(fm_get "$SANDBOX/f.md" pr)" "appended key readable"
  # The body must not gain the key — it belongs just before the closing fence.
  assert_eq "1" "$(grep -c '^pr:' "$SANDBOX/f.md" | tr -d ' ')" "exactly one pr: line"
}

test_fm_set_refuses_file_without_frontmatter() {
  printf '# no fence here\n' > "$SANDBOX/f.md"
  run_rc 1 fm_set "$SANDBOX/f.md" phase "done"
  assert_contains "$OUT" "no frontmatter" "diagnostic names the problem"
}

# --- plain YAML ----------------------------------------------------------------

test_yml_get_and_list() {
  cat > "$SANDBOX/stack.yml" <<'EOF'
stacks: [javascript, aws]
base_branch: main   # not dev
EOF
  assert_eq "javascript aws" "$(yml_list "$SANDBOX/stack.yml" stacks)" "inline stacks"
  assert_eq "main" "$(yml_get "$SANDBOX/stack.yml" base_branch)" "comment stripped"
  assert_eq "" "$(yml_get "$SANDBOX/missing.yml" anything)" "missing file is empty, not fatal"
}

test_yml_clean_hash_needs_preceding_space() {
  printf 'value: foo#bar\n' > "$SANDBOX/y.yml"
  assert_eq "foo#bar" "$(yml_get "$SANDBOX/y.yml" value)" "foo#bar is data, not comment"
}

# --- registry ------------------------------------------------------------------

test_registry_entries_parses_entries_in_any_field_order() {
  cat > "$SANDBOX/registry.yml" <<'EOF'
# my projects
projects:
  - name: alpha
    path: ~/code/alpha
    stacks: [js, aws]
  - path: "/opt/beta"
    name: beta
    stacks:
      - rust
      - aws   # trailing comment
  - name: broken
EOF
  local expected
  expected="$(printf 'alpha\t~/code/alpha\tjs aws\nbeta\t/opt/beta\trust aws')"
  assert_eq "$expected" "$(registry_entries "$SANDBOX/registry.yml")" \
    "TSV rows; entry with no path skipped"
}

test_registry_path_for_expands_tilde() {
  printf -- '- name: alpha\n  path: ~/code/alpha\n' > "$SANDBOX/registry.yml"
  assert_eq "$HOME/code/alpha" "$(registry_path_for "$SANDBOX/registry.yml" alpha)"
  assert_eq "" "$(registry_path_for "$SANDBOX/registry.yml" nope)" "unknown name is empty, exit 0"
}

test_expand_tilde() {
  assert_eq "$HOME" "$(expand_tilde "~")"
  # Passing a LITERAL ~/ is the point of the test.
  # shellcheck disable=SC2088
  assert_eq "$HOME/x/y" "$(expand_tilde "~/x/y")"
  assert_eq "/abs/path" "$(expand_tilde "/abs/path")" "absolute path untouched"
  assert_eq "" "$(expand_tilde "")" "empty stays empty"
}

# --- misc ----------------------------------------------------------------------

test_usage_from_header() {
  cat > "$SANDBOX/tool.sh" <<'EOF'
#!/usr/bin/env bash
# tool.sh — does a thing.
#
# Usage: tool.sh <arg>
set -e
# a later comment that must NOT be printed
EOF
  local expected
  expected="$(printf 'tool.sh — does a thing.\n\nUsage: tool.sh <arg>')"
  assert_eq "$expected" "$(usage_from_header "$SANDBOX/tool.sh")"
}

test_spec_declared_repos() {
  mkdir -p "$SANDBOX/spec"
  printf -- '---\nrepos: [alpha, beta]\n---\n' > "$SANDBOX/spec/spec.md"
  assert_eq "alpha beta" "$(spec_declared_repos "$SANDBOX/spec")"
  assert_eq "" "$(spec_declared_repos "$SANDBOX/nonexistent")" "no spec.md is empty, not fatal"
}

# --- base branch ----------------------------------------------------------------

# A repo without `dev` and no stack.yml base_branch failed its first worktree
# cut with "fatal: invalid reference: origin/dev".
test_default_base_prefers_dev_then_the_default_branch() {
  local r="$SANDBOX/repo" o="$SANDBOX/origin.git"
  fixture_git init -q --bare -b trunk "$o"
  fixture_git init -q -b trunk "$r"
  fixture_git -C "$r" commit --allow-empty -qm fixture
  assert_eq dev "$(default_base "$r")" 'no candidate: the convention, so the error names it'
  fixture_git -C "$r" branch master
  assert_eq master "$(default_base "$r")" 'a local master'
  fixture_git -C "$r" remote add origin "$o"
  fixture_git -C "$r" push -q origin trunk
  fixture_git -C "$r" remote set-head origin trunk
  assert_eq trunk "$(default_base "$r")" 'origin/HEAD before main/master'
  fixture_git -C "$r" branch dev
  assert_eq dev "$(default_base "$r")" 'dev wins when the repo has it'
}

test_repo_base_reads_the_checkout_then_the_main_one_then_the_default() {
  local r="$SANDBOX/repo" wt="$SANDBOX/wt"
  fixture_git init -q -b dev "$r"
  fixture_git -C "$r" commit --allow-empty -qm fixture
  fixture_git -C "$r" worktree add -q -b spec/001-foo "$wt"
  assert_eq dev "$(repo_base "$wt")" 'no stack.yml: the default'
  mkdir -p "$r/.specify" "$wt/.specify"
  echo 'base_branch: trunk' > "$r/.specify/stack.yml"
  assert_eq trunk "$(repo_base "$wt")" 'a worktree without one reads the main checkout'
  echo 'base_branch: release' > "$wt/.specify/stack.yml"
  assert_eq release "$(repo_base "$wt")" "the worktree's own wins"
}

test_worktree_cut_on_a_repo_without_dev() {
  local r="$SANDBOX/repo"
  fixture_git init -q -b main "$r"
  mkdir -p "$r/.specify/specs/001-foo"
  printf -- '---\n---\n' > "$r/.specify/specs/001-foo/spec.md"
  fixture_git -C "$r" add -A
  fixture_git -C "$r" commit -qm fixture
  run_rc 0 bash "$SCRIPTS/spec-worktree.sh" "$r/.specify/specs/001-foo"
  assert_contains "$OUT" 'creating spec/001-foo from main'
  assert_eq spec/001-foo "$(git -C "$SANDBOX/repo.worktrees/001-foo" rev-parse --abbrev-ref HEAD 2>&1)" 'worktree branch'
  assert_eq '' "$(git -C "$r" config branch.spec/001-foo.sddBase)" 'the default base is not recorded'
  fixture_git -C "$r" branch release
  run_rc 0 bash "$SCRIPTS/spec-worktree.sh" --base release "$r/.specify/specs/001-foo"
  assert_eq release "$(git -C "$r" config branch.spec/001-foo.sddBase)" 'the gate compares with the --base given'
}

t_run_all
