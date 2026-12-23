#!/usr/bin/env bash
# spec-worktree.sh — create (or reuse) a git worktree + branch for a spec.
#
# Cuts branch `spec/NNN-slug` from local `dev` (default base — it carries the spec
# docs you committed there; warns if local dev is behind origin; a repo without
# dev falls back to its default branch, lib.sh default_base) and adds a worktree at:
#     <repo-parent>/<repo-name>.worktrees/NNN-slug
# The worktree is a sibling of the repo, OUTSIDE the working tree — no .gitignore
# entry needed and no nested-git noise.
#
# UMBRELLA SPECS (spec.md has `repos:` frontmatter; the spec lives in the hub's
# specs/): the branch+worktree is cut in each DECLARED repo, not in the hub.
#   --repo <name>   cut/reuse for that one repo (path resolved via registry);
#                   prints its worktree path as the last line, same contract.
#   --all-repos     cut/reuse for every declared repo; prints one
#                   `<name>TAB<worktree>` line per repo instead.
#
# Idempotent: if a worktree already exists for the branch, its path is returned.
# Prints the absolute worktree path as the LAST line of stdout; all diagnostics
# go to stderr, so callers can do:  WT="$(spec-worktree.sh <spec-dir> | tail -1)"
#
# TEARDOWN (after merge): --remove detaches the worktree (refuses if it has
# uncommitted changes) and keeps its run telemetry; add --delete-branch to also
# delete spec/NNN-slug when it's fully merged. Umbrella: combine with
# --repo <name> or --all-repos.
#
# Usage:
#   spec-worktree.sh <spec-dir>                 # e.g. .../.specify/specs/004-foo
#   spec-worktree.sh --project <repo> 004-foo   # by slug, repo explicit
#   spec-worktree.sh --base <ref> <spec-dir>    # override base branch (default dev, else the default branch)
#   spec-worktree.sh --repo <name> <spec-dir>   # umbrella: one declared repo
#   spec-worktree.sh --all-repos <spec-dir>     # umbrella: every declared repo
#   spec-worktree.sh --remove [--delete-branch] <spec-dir>   # post-merge teardown
#   spec-worktree.sh --help

set -euo pipefail

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DETECT="$HUB_DIR/scripts/project-detect.sh"
SYSMAP="$HUB_DIR/scripts/system-map.sh"
. "$HUB_DIR/scripts/lib.sh"

usage() { usage_from_header "$0"; exit 0; }

BASE=""   # --base wins; else .specify/stack.yml `base_branch:`; else default_base
PROJECT=""
SPEC_ARG=""
REPO_NAME=""
ALL_REPOS=0
REMOVE=0
DELETE_BRANCH=0

while (( $# )); do
  case "$1" in
    --help|-h) usage ;;
    --base) shift; BASE="${1:?--base needs a ref}" ;;
    --project) shift; PROJECT="${1:?--project needs a path}" ;;
    --repo) shift; REPO_NAME="${1:?--repo needs a repo name}" ;;
    --all-repos) ALL_REPOS=1 ;;
    --remove) REMOVE=1 ;;
    --delete-branch) DELETE_BRANCH=1 ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *) SPEC_ARG="$1" ;;
  esac
  shift
done

[[ -z "$SPEC_ARG" ]] && { echo "usage: spec-worktree.sh <spec-dir|NNN-slug>" >&2; exit 2; }

# Resolve slug + spec_dir, whether given a spec-dir path or a bare slug.
spec_dir=""
if [[ -d "$SPEC_ARG" ]]; then
  spec_dir="$(cd "$SPEC_ARG" && pwd)"
  slug="$(basename "$spec_dir")"
elif [[ -d "$HUB_DIR/specs/$SPEC_ARG" ]]; then
  spec_dir="$HUB_DIR/specs/$SPEC_ARG"   # bare slug naming a hub umbrella spec
  slug="$SPEC_ARG"
else
  slug="$SPEC_ARG"
fi

# Umbrella = spec.md declares `repos:` in its FRONTMATTER (body text is ignored).
declared_repos=""
[[ -n "$spec_dir" ]] && declared_repos="$(spec_declared_repos "$spec_dir")"

# Resolve base branch for a given repo: flag > its stack.yml `base_branch:` > default_base.
read_base() { yml_get "$1/.specify/stack.yml" base_branch; }
resolve_base() {  # <repo> — echoes the base ref name
  local repo="$1" base="$BASE" common main_root
  if [[ -z "$base" ]]; then
    base="$(read_base "$repo")"
    if [[ -z "$base" ]]; then
      common="$(git -C "$repo" rev-parse --git-common-dir 2>/dev/null || true)"
      [[ -n "$common" && "$common" != /* ]] && common="$repo/$common"
      main_root="$(dirname "$common")"
      [[ -d "$main_root" && "$main_root" != "$repo" ]] && base="$(read_base "$main_root")"
    fi
    [[ -n "$base" ]] || base="$(default_base "$repo")"
  fi
  echo "$base"
}

# cut_one <repo-path> — create/reuse branch spec/$slug + worktree; echoes wt path.
cut_one() {
  local repo="$1" base branch wt existing base_ref behind
  base="$(resolve_base "$repo")"
  branch="spec/$slug"
  wt="$(dirname "$repo")/$(basename "$repo").worktrees/$slug"

  # Reuse an existing worktree for this branch if there is one.
  # (substr, not $2 — a worktree path may contain spaces.)
  existing="$(git -C "$repo" worktree list --porcelain | awk -v b="refs/heads/$branch" '
    /^worktree /{ w=substr($0, 10) }
    /^branch /{ if (substr($0, 8)==b) print w }
  ')"
  if [[ -n "$existing" ]]; then
    [[ -d "$existing" && "$(git -C "$existing" symbolic-ref --quiet --short HEAD)" == "$branch" ]] || {
      echo "registered worktree is missing or no longer on $branch: $existing" >&2; return 1; }
    echo "reusing existing worktree for $branch: $existing" >&2
    echo "$existing"
    return 0
  fi

  # Base on LOCAL `$base` — it carries the spec docs you committed there. We fetch
  # only to warn when local is behind origin; we do NOT base on origin/$base, which
  # would silently drop locally-committed-but-unpushed spec docs.
  if git -C "$repo" show-ref --verify --quiet "refs/heads/$base"; then
    base_ref="$base"
  else
    base_ref="origin/$base"   # no local branch (e.g. fresh clone); fall back to remote
  fi
  if git -C "$repo" remote get-url origin >/dev/null 2>&1; then
    if git -C "$repo" fetch origin "$base" >/dev/null 2>&1; then
      if [[ "$base_ref" == "$base" ]]; then
        behind="$(git -C "$repo" rev-list --count "$base..origin/$base" 2>/dev/null || echo 0)"
        [[ "$behind" =~ ^[0-9]+$ && "$behind" -gt 0 ]] && \
          echo "warning: local $base is $behind commit(s) behind origin/$base — consider 'git -C $repo pull' before implementing" >&2
      fi
    else
      echo "fetch origin $base failed; basing on local $base" >&2
    fi
  fi

  mkdir -p "$(dirname "$wt")" || return 1

  if git -C "$repo" show-ref --verify --quiet "refs/heads/$branch"; then
    echo "branch $branch exists; attaching worktree at $wt" >&2
    git -C "$repo" worktree add "$wt" "$branch" >&2 || return 1
  else
    echo "creating $branch from $base_ref; worktree at $wt" >&2
    git -C "$repo" worktree add -b "$branch" "$wt" "$base_ref" >&2 || return 1
  fi

  echo "$wt"
}

# remove_one <repo-path> — detach the worktree for spec/$slug; optionally
# delete the branch when fully merged. Refuses a dirty worktree.
remove_one() {
  local repo="$1" branch="spec/$slug" wt rows="" telemetry=".specify/specs/$slug/notes/verification/telemetry.jsonl"
  wt="$(git -C "$repo" worktree list --porcelain | awk -v b="refs/heads/$branch" '
    /^worktree /{ w=substr($0, 10) }
    /^branch /{ if (substr($0, 8)==b) print w }
  ')"
  if [[ -z "$wt" ]]; then
    echo "no worktree for $branch in $repo — nothing to remove" >&2
    return 0
  fi
  if [[ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]]; then
    echo "REFUSED: worktree has uncommitted changes: $wt" >&2
    echo "commit or stash them first; a --remove must never destroy work" >&2
    return 1
  fi
  # When <repo-path> is the worktree itself, act from the main checkout (listed
  # first): this directory is about to go.
  [[ ! "$repo" -ef "$wt" ]] || repo="$(git -C "$wt" worktree list --porcelain | sed -n '1s/^worktree //p')"
  # Git ignores the run telemetry, so it goes with the worktree. Keep its rows in
  # the checkout /sdd:retro reads; a tracked file comes with the merge instead.
  if [[ -f "$wt/$telemetry" ]] && git -C "$wt" check-ignore -q "$telemetry"; then
    rows="$(cat "$wt/$telemetry")"
    { mkdir -p "$repo/${telemetry%/*}" && : >> "$repo/$telemetry"; } || return 1
  fi
  git -C "$repo" worktree remove "$wt" >&2 || return 1
  echo "removed worktree $wt" >&2
  [[ -z "$rows" ]] || printf '%s\n' "$rows" >> "$repo/$telemetry"
  if (( DELETE_BRANCH )); then
    if git -C "$repo" branch -d "$branch" >/dev/null 2>&1; then
      echo "deleted branch $branch (was fully merged)" >&2
    else
      echo "branch $branch not fully merged — left in place (git -C $repo branch -D $branch to force)" >&2
    fi
  fi
}

# act_one <repo-path> — cut or remove, per mode.
act_one() { if (( REMOVE )); then remove_one "$1"; else cut_one "$1"; fi; }

# --- Umbrella dispatch ---
if [[ -n "$declared_repos" ]]; then
  if [[ -n "$REPO_NAME" ]]; then
    list_has "$declared_repos" "$REPO_NAME" \
      || { echo "repo '$REPO_NAME' is not declared by this umbrella spec (declared: $declared_repos)" >&2; exit 1; }
    repo_path="$("$SYSMAP" path "$REPO_NAME")" || exit 1
    act_one "$repo_path"
    exit $?
  elif (( ALL_REPOS )); then
    rc=0
    for r in $declared_repos; do
      if ! repo_path="$("$SYSMAP" path "$r")"; then
        echo "skipping $r — not resolvable on this machine" >&2
        rc=1
        continue
      fi
      if (( REMOVE )); then
        remove_one "$repo_path" || rc=1
      # One failing repo must not abort the loop — keep cutting the rest.
      elif wt="$(cut_one "$repo_path")" && [[ -n "$wt" ]]; then
        printf '%s\t%s\n' "$r" "$wt"
      else
        echo "FAILED to cut worktree for $r — continuing with the rest" >&2
        rc=1
      fi
    done
    exit "$rc"
  else
    echo "umbrella spec ($slug) declares repos: $declared_repos" >&2
    echo "pass --repo <name> for one worktree, or --all-repos for all" >&2
    exit 2
  fi
fi

[[ -n "$REPO_NAME" || "$ALL_REPOS" == 1 ]] && \
  { echo "--repo/--all-repos only apply to umbrella specs (spec.md with repos: frontmatter)" >&2; exit 2; }

# --- Single-repo spec: resolve the one repo and cut/remove ---
if [[ -n "$spec_dir" ]]; then
  repo="$(git -C "$spec_dir" rev-parse --show-toplevel)"
else
  if [[ -z "$PROJECT" ]]; then
    PROJECT="$("$DETECT")" || { echo "cannot resolve project; pass --project or a spec-dir path" >&2; exit 1; }
  fi
  repo="$(cd "$PROJECT" && git rev-parse --show-toplevel)"
  # Bare slug: the spec must exist in this repo — a typo'd slug must not
  # silently cut a junk branch. (An umbrella slug resolves via the hub above.)
  if [[ -d "$repo/.specify/specs/$slug" ]]; then
    spec_dir="$repo/.specify/specs/$slug"
    # Re-check umbrella-ness now that we can see spec.md.
    declared_repos="$(spec_declared_repos "$spec_dir")"
    [[ -n "$declared_repos" ]] && {
      echo "$slug is an umbrella spec (declares: $declared_repos) — pass the hub spec dir with --repo/--all-repos" >&2
      exit 2
    }
  elif (( ! REMOVE )); then
    echo "no spec '$slug' in $repo/.specify/specs/ — check the slug (or pass the spec-dir path)" >&2
    exit 1
  fi
fi
act_one "$repo"
