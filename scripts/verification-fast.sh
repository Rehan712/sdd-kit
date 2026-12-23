#!/usr/bin/env bash
# verification-fast.sh — source-only fast verification engine (fast / off modes).
#
# Loaded automatically by verification-lib.sh. Uses Git's stat cache
# (ls-files --stage + diff-files + ls-files --others) with O(N+D) awk filtering
# and a single batched `git hash-object --no-filters --stdin-paths` call, plus
# semantic spec digests and stack.yml verification_inputs/verification_environment.
#
# Provides:
#   - PID-aware mutex locking (vf_fast_lock / vf_fast_unlock) for parallel [P] safety
#   - Staging/commit-invariant repo fingerprinting (vf_fast_fingerprint / vf_fast_gate_fingerprint)
#   - Lightweight worker receipts & anti-fabrication acceptance (vf_fast_record_receipt / vf_fast_accept)
#   - Cached floor & checkpoint execution with compact summary.txt receipts
#   - Round control with --ensure-floor and AC-ID completeness validation on READY
#   - Release guard verifying both sealed gate verdicts against current HEAD

# Bound a single-line output to $1 bytes while always preserving its trailing newline.
vf_bound_line() { # <max-bytes> <text>
  local max="$1" text="$2" cut
  (( max > 1 )) || { printf '\n'; return 0; }
  cut="$(printf '%s' "$text" | head -c "$((max-1))")"
  printf '%s\n' "$cut"
}

# PID-aware mutex lock for fast/off concurrent writers (parallel [P] tasks,
# fast-cache updates, evidence/tasks updates). Strict mode keeps vf_lock's
# immediate-failure semantics intact.
vf_fast_lock() { # <spec> [max-tenths=100]
  local spec="$1" max_wait="${2:-100}" path token tries=0 owner='' pid='' dead_ticks=0
  [[ -z "${VF_FAST_LOCK_PATH:-}" ]] || { echo 'fast lock: nested acquisition refused' >&2; return 3; }
  mkdir -p "$spec/notes/verification" || return 3
  path="$spec/notes/verification/fast.lock"
  token="$$:$RANDOM:$RANDOM"
  while ! mkdir "$path" 2>/dev/null; do
    owner="$(cat "$path/owner" 2>/dev/null || true)"
    pid="${owner%%:*}"
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$pid" 2>/dev/null; then
      dead_ticks=$((dead_ticks+1))
      if (( dead_ticks >= 3 )); then
        rm -f "$path/owner" 2>/dev/null || true
        rmdir "$path" 2>/dev/null || true
        dead_ticks=0
        continue
      fi
    else
      dead_ticks=0
    fi
    tries=$((tries+1))
    if (( tries > max_wait )); then
      printf 'fast lock timed out: %s (owner: %s)\n' "$path" "${owner:-unknown}" >&2
      return 3
    fi
    sleep 0.1 2>/dev/null || sleep 1
  done
  if ! printf '%s\n' "$token" > "$path/owner"; then
    rmdir "$path" 2>/dev/null || true
    return 3
  fi
  VF_FAST_LOCK_PATH="$path" VF_FAST_LOCK_TOKEN="$token"
}

vf_fast_unlock() {
  if [[ -n "${VF_FAST_LOCK_PATH:-}" && ! -L "$VF_FAST_LOCK_PATH" &&
        -f "$VF_FAST_LOCK_PATH/owner" && ! -L "$VF_FAST_LOCK_PATH/owner" ]] &&
      [[ "$(cat "$VF_FAST_LOCK_PATH/owner" 2>/dev/null || true)" == "${VF_FAST_LOCK_TOKEN:-}" ]]; then
    rm -f "$VF_FAST_LOCK_PATH/owner" && rmdir "$VF_FAST_LOCK_PATH" 2>/dev/null || true
  fi
  VF_FAST_LOCK_PATH='' VF_FAST_LOCK_TOKEN=''
}

# Keep at most $2 newest .ok cache entries (preserving all receipt-*.nul files).
vf_fast_prune_cache() { # <cache-dir> [keep=64]
  local cache_dir="$1" keep="${2:-64}" count=0 f
  [[ -d "$cache_dir" ]] || return 0
  # ls -t lists newest first; safe because cache filenames are <64-hex>.ok.
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    count=$((count+1))
    if (( count > keep )); then rm -f "$cache_dir/$f" 2>/dev/null || true; fi
  done < <(cd "$cache_dir" && ls -1t -- *.ok 2>/dev/null || true)
}

# Staging/commit-invariant fast repository fingerprint (v3).
# Uses Git's stat cache + O(N+D) awk filtering + a single batched
# `git hash-object --no-filters --stdin-paths` call for regular dirty/untracked
# files, handles submodules, scopes spec exclusions to the active spec, and
# incorporates stack.yml verification_inputs and verification_environment.
vf_fast_fingerprint() ( # <spec> <repo> -> 64-hex sha256 digest
  local spec="$1" repo="$2" tmp own fold=0 path mode oid ep sub_head sub_st
  spec="$(cd "$spec" && pwd -P)" || return 3
  repo="$(cd "$repo" && pwd -P)" || return 3
  ! vf_case_folds "$spec" || fold=1
  own="$(vf_bookkeeping_anchor "$spec" "$repo" "$fold")"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/vf-fast-fp.XXXXXX")" || return 3
  trap 'rm -rf "$tmp"' EXIT
  (
    vf_git_local_unset || exit 3
    unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
    [[ "$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" == "$repo" ]] || {
      echo 'verification inputs: Git worktree root required' >&2; exit 3;
    }
    # Exclude sealed run ledgers globally (matching vf_run_ledger_path; note
    # other specs' notes/verification/reports/** remain hashed as source) and
    # exclude bookkeeping + spec artifacts ONLY for the active spec ($own).
    local ex=(
      '.'
      ':(top,glob,exclude).specify/specs/*/notes/captures/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/captures/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/floors/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/checkpoints/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/rounds/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/accepted/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/fast-cache/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/returns/**'
      ':(top,glob,exclude).specify/specs/*/notes/verification/floor-latest'
      ':(top,glob,exclude).specify/specs/*/notes/verification/lock'
      ':(top,glob,exclude).specify/specs/*/notes/verification/fast.lock'
    )
    if [[ -n "$own" ]]; then
      ex+=(
        ":(top,glob,exclude)$own/notes/captures/**"
        ":(top,glob,exclude)$own/notes/verification/**"
        ":(top,glob,exclude)$own/.tasks.accept.*"
        ":(top,literal,exclude)$own/notes/evidence.md"
        ":(top,literal,exclude)$own/notes/opponent.md"
        ":(top,literal,exclude)$own/notes/reality-check.md"
        ":(top,literal,exclude)$own/STATUS.md"
        ":(top,literal,exclude)$own/spec.md"
        ":(top,literal,exclude)$own/plan.md"
        ":(top,literal,exclude)$own/tasks.md"
      )
    fi
    git -C "$repo" ls-files --stage -z -- "${ex[@]}" > "$tmp/stage" || exit 3
    git -C "$repo" diff-files --name-only -z -- "${ex[@]}" > "$tmp/dirty" || exit 3
    git -C "$repo" ls-files --others --exclude-standard -z -- "${ex[@]}" > "$tmp/untracked" || exit 3

    # O(N+D) stage filtering in BSD/GNU-safe awk. Map NUL->\n and any literal
    # \n in a filename to \001 so every NUL record is one exact awk line.
    : > "$tmp/submods"
    : > "$tmp/unmerged"
    : > "$tmp/clean.entries"
    tr '\n\0' '\001\n' < "$tmp/dirty" > "$tmp/dirty.lines" || exit 3
    tr '\n\0' '\001\n' < "$tmp/stage" > "$tmp/stage.lines" || exit 3
    LC_ALL=C awk -F '\t' -v own="$own" -v fold="$fold" \
      -v subfile="$tmp/submods" -v unmfile="$tmp/unmerged" '
      function lc(s) { return fold ? tolower(s) : s }
      function is_bookkeeping(p,   lp, lo) {
        if (own == "") return 0
        lp = lc(p); lo = lc(own)
        if (index(lp, lo "/") != 1) return 0
        p = substr(lp, length(lo) + 2)
        if (index(p, ".tasks.accept.") == 1) return 1
        if (index(p, "notes/captures/") == 1) return 1
        if (index(p, "notes/verification/") == 1) return 1
        if (p == "notes/evidence.md" || p == "notes/opponent.md" || p == "notes/reality-check.md") return 1
        if (p == "spec.md" || p == "plan.md" || p == "tasks.md" || p == (fold ? "status.md" : "STATUS.md")) return 1
        return 0
      }
      function is_run_ledger(p,   rest, slash) {
        if (index(p, ".specify/specs/") != 1) return 0
        rest = substr(p, 16)
        slash = index(rest, "/")
        if (!slash) return 0
        rest = substr(rest, slash + 1)
        if (index(rest, "notes/verification/reports/") == 1) return 0
        if (index(rest, "notes/captures/") == 1 || index(rest, "notes/verification/") == 1) return 1
        return 0
      }
      pass == 1 { dirty[$0] = 1; next }
      {
        tab = index($0, "\t")
        if (!tab) next
        head = substr($0, 1, tab - 1)
        path = substr($0, tab + 1)
        if (is_bookkeeping(path) || is_run_ledger(path)) next
        split(head, h, " ")
        mode = h[1]; oid = h[2]; stg = h[3]
        if (path in dirty) {
          if (mode == "160000" && !seen_sub[path]++) print path > subfile
          next
        }
        if (stg != "0") {
          if (!seen_unm[path]++) print path > unmfile
          next
        }
        if (index(path, "\001") > 0) {
          # Defer paths containing literal newlines to the working-tree pass.
          if (!seen_unm[path]++) print path > unmfile
          next
        }
        printf "%s\t%s\t%s\n", path, mode, oid
      }
    ' pass=1 "$tmp/dirty.lines" pass=2 "$tmp/stage.lines" > "$tmp/clean.entries" || exit 3

    # Build combined unique list of working-tree paths to hash (dirty + untracked + unmerged).
    : > "$tmp/batch.paths"
    : > "$tmp/batch.meta"
    : > "$tmp/special.entries"
    : > "$tmp/work.seen"
    is_active_spec_doc() { # <path>
      local p="$1" lp="$1" lo="$own" st='STATUS.md'
      [[ -n "$own" ]] || return 1
      if (( fold )); then
        lp="$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')"
        lo="$(printf '%s' "$own" | tr '[:upper:]' '[:lower:]')"
        st='status.md'
      fi
      case "$lp" in
        "$lo"/spec.md|"$lo"/plan.md|"$lo"/tasks.md|"$lo"/"$st") return 0;;
      esac
      return 1
    }
    queue_working_path() { # <repo-relative path>
      local p="$1"
      vf_bookkeeping_path "$p" "$own" "$fold" && return 0
      vf_run_ledger_path "$p" && return 0
      is_active_spec_doc "$p" && return 0
      if [[ -L "$repo/$p" ]]; then
        mode=120000
        oid="$(readlink "$repo/$p" | git -C "$repo" hash-object --stdin)" || return 3
        if [[ -f "$repo/$p" ]]; then oid="$oid:$(vf_hash "$repo/$p")"; fi
        case "$p" in *$'\n'*|*$'\t'*) ep="$(printf '%s' "$p" | vf_hash /dev/stdin)";; *) ep="$p";; esac
        printf '%s\t%s\t%s\n' "$ep" "$mode" "$oid" >> "$tmp/special.entries"
      elif [[ -f "$repo/$p" ]]; then
        mode=100644; [[ ! -x "$repo/$p" ]] || mode=100755
        # git hash-object --stdin-paths treats leading '"' as C-quoted and splits on '\n'.
        case "$p" in
          \"*|*$'\n'*|*$'\t'*)
            oid="$(git -C "$repo" hash-object --no-filters -- "$repo/$p")" || return 3
            case "$p" in *$'\n'*|*$'\t'*) ep="$(printf '%s' "$p" | vf_hash /dev/stdin)";; *) ep="$p";; esac
            printf '%s\t%s\t%s\n' "$ep" "$mode" "$oid" >> "$tmp/special.entries"
            ;;
          *)
            printf '%s\n' "$p" >> "$tmp/batch.paths"
            printf '%s\t%s\n' "$p" "$mode" >> "$tmp/batch.meta"
            ;;
        esac
      elif [[ -d "$repo/$p" ]]; then
        # Dirty submodule directory: record HEAD + working-tree status digest.
        if [[ -s "$tmp/submods" ]] && grep -Fx -- "$p" "$tmp/submods" >/dev/null 2>&1; then
          sub_head="$(git -C "$repo/$p" rev-parse HEAD 2>/dev/null || echo 'no-head')"
          sub_st="$(git -C "$repo/$p" status --porcelain=v1 -z --untracked-files=all 2>/dev/null | vf_hash /dev/stdin)" || return 3
          case "$p" in *$'\n'*|*$'\t'*) ep="$(printf '%s' "$p" | vf_hash /dev/stdin)";; *) ep="$p";; esac
          printf '%s\t160000\t%s:%s\n' "$ep" "$sub_head" "$sub_st" >> "$tmp/special.entries"
        fi
      fi
    }
    if [[ -s "$tmp/dirty" ]]; then
      while IFS= read -r -d '' path; do queue_working_path "$path" || exit 3; done < "$tmp/dirty"
    fi
    if [[ -s "$tmp/untracked" ]]; then
      while IFS= read -r -d '' path; do queue_working_path "$path" || exit 3; done < "$tmp/untracked"
    fi
    if [[ -s "$tmp/unmerged" ]]; then
      while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        path="$(printf '%s' "$path" | tr '\001' '\n')"
        queue_working_path "$path" || exit 3
      done < "$tmp/unmerged"
    fi
    : > "$tmp/batch.entries"
    if [[ -s "$tmp/batch.paths" ]]; then
      (cd "$repo" && git hash-object --no-filters --stdin-paths) < "$tmp/batch.paths" > "$tmp/batch.oids" || exit 3
      paste -d $'\t' "$tmp/batch.meta" "$tmp/batch.oids" > "$tmp/batch.entries" || exit 3
    fi
    cat "$tmp/clean.entries" "$tmp/batch.entries" "$tmp/special.entries" | LC_ALL=C sort -u > "$tmp/tree.sorted" || exit 3

    {
      printf 'fast-fp:v3\0%s\0' "$repo"
      cat "$tmp/tree.sorted"
      # Active spec semantic files (checkbox/Evidence/status/updated stripped).
      printf '\0spec\0'
      for path in spec.md plan.md tasks.md STATUS.md; do
        [[ -f "$spec/$path" ]] || continue
        vf_semantic_file ".specify/specs/active/$path" "$spec/$path" "$tmp/sem" || exit 3
        printf '%s\0%s\0' "$path" "$(vf_hash "$tmp/sem")"
      done
      # Project stack.yml + declared verification_inputs & verification_environment.
      if [[ -f "$repo/.specify/stack.yml" ]]; then
        printf '\0stack\0%s\0' "$(vf_hash "$repo/.specify/stack.yml")"
        vf_config "$repo/.specify/stack.yml" "" "$tmp/stack-cfg" || exit 3
        if [[ -s "$tmp/stack-cfg/inputs.nul" ]]; then
          printf '\0inputs\0'
          local inp subf
          while IFS= read -r -d '' inp; do
            [[ -n "$inp" ]] || continue
            if [[ -L "$repo/$inp" ]]; then
              oid="$(readlink "$repo/$inp" | git -C "$repo" hash-object --stdin)" || exit 3
              if [[ -f "$repo/$inp" ]]; then oid="$oid:$(vf_hash "$repo/$inp")"; fi
              printf 'link\0%s\0%s\0' "$inp" "$oid"
            elif [[ -f "$repo/$inp" ]]; then
              printf 'file\0%s\0%s\0' "$inp" "$(vf_hash "$repo/$inp")"
            elif [[ -d "$repo/$inp" ]]; then
              printf 'dir\0%s\0' "$inp"
              while IFS= read -r subf; do
                [[ -f "$subf" && ! -L "$subf" ]] || continue
                printf '%s\0%s\0' "${subf#"$repo/"}" "$(vf_hash "$subf")"
              done < <(find "$repo/$inp" -type f 2>/dev/null | LC_ALL=C sort)
            else
              printf 'missing\0%s\0' "$inp"
            fi
          done < "$tmp/stack-cfg/inputs.nul"
        fi
        if [[ -s "$tmp/stack-cfg/environment.nul" ]]; then
          printf '\0env\0'
          local ekey erc
          { while IFS= read -r -d '' ekey; do printf '%s\n' "$ekey"; done < "$tmp/stack-cfg/environment.nul"; } \
            | LC_ALL=C sort -u > "$tmp/env-names" || exit 3
          while IFS= read -r ekey; do
            [[ -n "$ekey" ]] || continue
            vf_caller_env "$ekey" "$tmp/env-val"; erc=$?
            if (( erc == 0 )); then
              printf '%s\0present\0%s\0' "$ekey" "$(vf_hash "$tmp/env-val")"
            elif (( erc == 1 )); then
              printf '%s\0unset\0\0' "$ekey"
            else
              exit 3
            fi
          done < "$tmp/env-names"
        fi
      fi
    } > "$tmp/fp-stream" || exit 3
  ) || return 3
  vf_hash "$tmp/fp-stream"
)

vf_fast_gate_fingerprint() ( # <spec> <roots.nul> <combined-out> [per-root-digests]
  local spec="$1" roots="$2" out="$3" catalog="${4:-}" repo digest
  : > "$out" || return 3
  if [[ -n "$catalog" ]]; then : > "$catalog" || return 3; fi
  while IFS= read -r -d '' repo; do
    digest="$(vf_fast_fingerprint "$spec" "$repo")" || return 3
    printf '%s\0%s\0' "$repo" "$digest" >> "$out" || return 3
    if [[ -n "$catalog" ]]; then printf '%s\0%s\0' "$repo" "$digest" >> "$catalog" || return 3; fi
  done < "$roots"
  vf_hash "$out"
)

# Record a lightweight fast-mode execution receipt for anti-fabrication acceptance.
# Sets VF_FAST_RECEIPT_ID. Caller holds no lock; acquires vf_fast_lock internally.
vf_fast_record_receipt() { # <spec> <task> <exit> <cmd-str> <keyline> <digest> <ts>
  local spec="$1" task="$2" rc="$3" cmd_str="$4" keyline="$5" digest="$6" ts="$7"
  local cache_dir="$spec/notes/verification/fast-cache" raw id file
  raw="$(printf '%s\0%s\0%s\0%s\0%s\0' "$task" "$cmd_str" "$rc" "$digest" "$ts" | vf_hash /dev/stdin)" || return 3
  id="FAST-${raw:0:12}"
  file="$cache_dir/receipt-$id.nul"
  vf_fast_lock "$spec" || return 3
  mkdir -p "$cache_dir" || { vf_fast_unlock; return 3; }
  printf '%s\0' version 1 id "$id" task "$task" exit "$rc" command "$cmd_str" key "$keyline" digest "$digest" timestamp "$ts" \
    > "$file.tmp.$$" && mv "$file.tmp.$$" "$file" || { rm -f "$file.tmp.$$"; vf_fast_unlock; return 3; }
  vf_fast_unlock
  # shellcheck disable=SC2034
  VF_FAST_RECEIPT_ID="$id"
}

# Fast-mode deterministic acceptance for `spec-gate.sh accept` / `spec-task.sh done --return-file`.
# Validates a worker's Verification-Return: fast (or Manual observation) against the real
# execution receipt in fast-cache/ (zero vf_snapshot calls) and ticks tasks.md under lock.
vf_fast_accept() { # <spec> <task> <return-file>
  local spec="$1" task="$2" retfile="$3" parsed rc_ver='' rc_task='' rc_id='' rc_digest='' rc_manual=''
  local receipt_file cmd_str keyline ev
  [[ -f "$retfile" && ! -L "$retfile" ]] || { echo 'accept rejected: return file missing or linked' >&2; return 3; }
  spec="$(cd "$spec" && pwd -P)" || return 3
  parsed="$(awk '
    /^Verification-Return:[[:space:]]*/ { sub(/^Verification-Return:[[:space:]]*/, ""); ver=$0; next }
    /^Task:[[:space:]]*/ { sub(/^Task:[[:space:]]*/, ""); task=$0; next }
    /^Receipt:[[:space:]]*/ { sub(/^Receipt:[[:space:]]*/, ""); id=$0; next }
    /^Digest:[[:space:]]*/ { sub(/^Digest:[[:space:]]*/, ""); dig=$0; next }
    /^Manual observation:[[:space:]]*/ { sub(/^Manual observation:[[:space:]]*/, ""); man=$0; next }
    END { printf "%s\t%s\t%s\t%s\t%s\n", ver, task, id, dig, man }
  ' "$retfile")" || return 3
  IFS=$'\t' read -r rc_ver rc_task rc_id rc_digest rc_manual <<< "$parsed"
  if [[ "$rc_ver" != fast && "$rc_ver" != 1 ]]; then
    echo "accept rejected: unsupported Verification-Return version '${rc_ver:-<missing>}'" >&2
    return 3
  fi
  if [[ "$rc_task" != "$task" ]]; then
    echo "accept rejected: return Task '${rc_task:-<missing>}' does not match $task" >&2
    return 3
  fi
  if [[ -n "$rc_manual" ]]; then
    ev="manual: $rc_manual ($(date +%Y-%m-%d))"
  else
    [[ "$rc_id" =~ ^FAST-[a-f0-9]{12}$ ]] || {
      echo "accept rejected: missing or invalid Receipt ID '${rc_id:-<missing>}' (run spec-run.sh --from-task --no-tick --summary --return)" >&2
      return 3
    }
    receipt_file="$spec/notes/verification/fast-cache/receipt-$rc_id.nul"
    [[ -f "$receipt_file" && ! -L "$receipt_file" ]] || {
      echo "accept rejected: receipt $rc_id not found in notes/verification/fast-cache" >&2
      return 3
    }
    vf_meta_load "$receipt_file" 'version id task exit command key digest timestamp' || return 3
    [[ "$(vf_meta_get id)" == "$rc_id" && "$(vf_meta_get task)" == "$task" ]] || {
      echo "accept rejected: receipt $rc_id does not belong to $task" >&2; return 3
    }
    [[ "$(vf_meta_get exit)" == 0 ]] || {
      echo "accept rejected: receipt $rc_id did not pass (exit=$(vf_meta_get exit))" >&2; return 3
    }
    if [[ -n "$rc_digest" && "$(vf_meta_get digest)" != "$rc_digest" ]]; then
      echo "accept rejected: receipt $rc_id digest mismatch" >&2; return 3
    fi
    cmd_str="$(vf_meta_get command)"
    keyline="$(vf_meta_get key)"
    ev="\`$cmd_str → $keyline ($rc_id, see notes/evidence.md)\` ($(date +%Y-%m-%d))"
  fi
  bash "$HUB_DIR/scripts/spec-task.sh" "done" "$spec" "$task" --evidence "$ev" >/dev/null || return $?
  printf 'accept accepted task=%s mode=%s receipt=%s\n' "$task" "$VF_POLICY_MODE" "${rc_id:-manual}"
}

# Fast round history: sets VF_ROUND_LAST, VF_ROUND_TIME, VF_ROUND_VERDICT,
# VF_ROUND_SOURCE, VF_ROUND_FLOOR, VF_ROUND_STYLE from round ledgers + report.
vf_fast_round_history() { # <spec> <gate>
  local spec="$1" gate="$2" dir n max=0 report line stamp verdict floor source
  report="$spec/notes/$gate.md"
  # shellcheck disable=SC2034
  VF_ROUND_LAST=0 VF_ROUND_TIME='' VF_ROUND_VERDICT='' VF_ROUND_SOURCE='' VF_ROUND_FLOOR='' VF_ROUND_STYLE='fast' VF_ROUND_DATE=''
  for dir in "$spec/notes/verification/rounds/$gate"/ROUND-*; do
    [[ -d "$dir" && -f "$dir/report.sha256" ]] || continue
    n="${dir##*/ROUND-}"
    [[ "$n" =~ ^[1-9][0-9]{0,8}$ ]] || continue
    if (( n > max )); then
      max="$n"
      if [[ -f "$dir/completed.nul" ]]; then
        vf_meta_load "$dir/completed.nul" 'round timestamp source floor verdict' || return 3
        VF_ROUND_TIME="$(vf_meta_get timestamp)"
        # shellcheck disable=SC2034
        VF_ROUND_SOURCE="$(vf_meta_get source)"
        # shellcheck disable=SC2034
        VF_ROUND_FLOOR="$(vf_meta_get floor)"
        # shellcheck disable=SC2034
        VF_ROUND_VERDICT="$(vf_meta_get verdict)"
      elif [[ -f "$dir/meta.nul" ]]; then
        vf_meta_load "$dir/meta.nul" 'version gate round floor source reserved' || return 3
        VF_ROUND_TIME="$(vf_meta_get reserved)"
        # shellcheck disable=SC2034
        VF_ROUND_SOURCE="$(vf_meta_get source)"
        # shellcheck disable=SC2034
        VF_ROUND_FLOOR="$(vf_meta_get floor)"
      fi
    fi
  done
  if [[ -f "$report" ]]; then
    line="$(awk "$_VF_AWK_FENCE"'
      { q = vf_quoted($0) }
      !q && /^## Round [1-9][0-9]*$/ { n=$3+0; if (n>m) { m=n; ts=""; v=""; s=""; fl="" } }
      !q && m>0 && /^\*\*Timestamp:\*\*[[:space:]]*/ { x=$0; sub(/^\*\*Timestamp:\*\*[[:space:]]*/,"",x); if (ts=="") ts=x }
      !q && m>0 && /^\*\*Verdict:\*\*[[:space:]]*/ { x=$0; sub(/^\*\*Verdict:\*\*[[:space:]]*/,"",x); if (v=="") v=x }
      !q && m>0 && /^\*\*Source:\*\*[[:space:]]*/ { x=$0; sub(/^\*\*Source:\*\*[[:space:]]*/,"",x); if (s=="") s=x }
      !q && m>0 && /^\*\*Floor:\*\*[[:space:]]*/ { x=$0; sub(/^\*\*Floor:\*\*[[:space:]]*/,"",x); if (fl=="") fl=x }
      END { printf "%d\t%s\t%s\t%s\t%s\n", m+0, ts, v, s, fl }
    ' "$report")" || return 3
    IFS=$'\t' read -r n stamp verdict source floor <<< "$line"
    if (( n > max )); then
      max="$n"
      [[ -z "$stamp" ]] || VF_ROUND_TIME="$stamp"
      # shellcheck disable=SC2034
      [[ -z "$verdict" ]] || VF_ROUND_VERDICT="$verdict"
      # shellcheck disable=SC2034
      [[ -z "$source" ]] || VF_ROUND_SOURCE="$source"
      # shellcheck disable=SC2034
      [[ -z "$floor" ]] || VF_ROUND_FLOOR="$floor"
    fi
  fi
  VF_ROUND_LAST="$max"
}

vf_fast_run_check() { # <spec> <repo> <fp> <records> <kind> <created-list> <summary-file> <display-cmd> -- <argv...>
  local spec="$1" repo="$2" fp="$3" records="$4" kind="$5" created="$6" summary_file="$7" display_cmd="$8"; shift 8
  [[ "${1:-}" == -- ]] || return 2; shift
  local cache_dir="$spec/notes/verification/fast-cache" key entry cap cached=0 rc=0 tmp_out argv_str key_line cached_fp cached_key
  mkdir -p "$cache_dir" || return 3
  key="$(printf '%s\0' "$fp" "$repo" "$@" | vf_hash /dev/stdin)" || return 3
  entry="$cache_dir/$key.ok"
  cap="FAST-${key:0:12}"
  if [[ -f "$entry" && ! -L "$entry" ]]; then
    cached_fp="$(sed -n '1s/^fp=//p' "$entry" 2>/dev/null || true)"
    # Backwards-compat with plain 1-line fp files from earlier fast-cache entries.
    if [[ "$cached_fp" == "$fp" ]]; then
      cached=1
      cached_key="$(sed -n '2s/^key=//p' "$entry" 2>/dev/null || true)"
      key_line="${cached_key:-(cached pass)}"
    elif [[ -z "$cached_fp" && "$(cat "$entry" 2>/dev/null || true)" == "$fp" ]]; then
      cached=1
      key_line='(cached pass)'
    fi
  fi
  if (( ! cached )); then
    tmp_out="$(mktemp "${TMPDIR:-/tmp}/vf-fast-run.XXXXXX")" || return 3
    (cd "$repo" && vf_caller_locale && "$@") > "$tmp_out" 2>&1
    rc=$?
    key_line="$(awk 'NF {line=$0} END {print line}' "$tmp_out")"
    key_line="$(printf '%s' "${key_line:-(no output)}" | vf_escape | head -c 240)"
    if (( rc != 0 )); then
      rm -f "$entry"
      printf -v argv_str '%s ' "$@"
      vf_bound_line "$VF_SUCCESS_BYTES" \
        "check=$kind command=$(printf '%s' "$argv_str" | vf_escape | head -c 450) exit=$rc key=$key_line"
      vf_diagnostics "$tmp_out"
      rm -f "$tmp_out"
      return "$rc"
    fi
    rm -f "$tmp_out"
    vf_fast_lock "$spec" || return 3
    mkdir -p "$cache_dir" || { vf_fast_unlock; return 3; }
    printf 'fp=%s\nkey=%s\n' "$fp" "$key_line" > "$entry.tmp.$$" && mv "$entry.tmp.$$" "$entry" || {
      rm -f "$entry.tmp.$$"; vf_fast_unlock; return 3;
    }
    vf_fast_unlock
    printf '%s\n' "$entry" >> "$created"
  fi
  printf -v argv_str '%s ' "$@"
  printf '%s\0' "$kind" "$repo" "$repo" "$argv_str" "$cap" "$cached" >> "$records"
  if [[ -n "$summary_file" ]]; then
    local status_tag='executed'; (( ! cached )) || status_tag='cached'
    printf '[PASS %s] %s | %s | %s\n' "$status_tag" "$kind" "$display_cmd" "$key_line" >> "$summary_file"
  fi
}

# Clean up any cache entries created during an aborted run if source inputs drifted mid-run.
vf_fast_rollback_if_drifted() { # <spec> <roots.nul> <before-fp> <created-cache> <tmp-out>
  local spec="$1" roots="$2" before="$3" created="$4" out="$5" now v
  [[ -s "$created" ]] || return 0
  now="$(vf_fast_gate_fingerprint "$spec" "$roots" "$out" 2>/dev/null || true)"
  if [[ "$now" != "$before" ]]; then
    while IFS= read -r v; do [[ -z "$v" ]] || rm -f "$v"; done < "$created"
  fi
}

vf_fast_floor() { # <spec> <gate-or-empty> <force-suite:0|1>
  local spec="$1" gate="${2:-}" force_suite="${3:-0}" tmp repo source after root_index=0 kind check_stage command v id final start records summary_body run_suite=1 suite_status='none' gate_total=0 task state rc=0
  spec="$(cd "$spec" && pwd -P)" || return 3
  mkdir -p "$spec/notes/verification/floors" || return 3
  tmp="$(mktemp -d "$spec/notes/verification/floors/.floor.XXXXXX")" || return 3
  # shellcheck disable=SC2034
  VF_GATE_STAGING="$tmp"
  records="$tmp/commands.nul"; : > "$records"
  summary_body="$tmp/summary.body"; : > "$summary_body"
  : > "$tmp/created-cache"
  : > "$tmp/bindings.nul"
  vf_gate_roots "$spec" "$tmp/roots.nul" || return 3
  vf_changed_checks "$spec" "$tmp/roots.nul" "$tmp/changed-checks.txt" || return 3
  source="$(vf_fast_gate_fingerprint "$spec" "$tmp/roots.nul" "$tmp/inputs.nul" "$tmp/repo-digests")" || return 3
  start="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  # In first-and-rc policy, opponent round 2+ skips the heavy gate_checks suite
  # (fixes already ran their targeted Verify; full suite runs before reality-check).
  if [[ "$force_suite" != 1 && "$VF_POLICY_FLOOR" == first-and-rc && "$gate" == opponent ]]; then
    vf_fast_round_history "$spec" opponent || return 3
    if (( VF_ROUND_LAST >= 1 )); then run_suite=0; fi
  fi
  # Optional: re-run completed tasks only when explicitly opted in.
  if [[ "$VF_POLICY_RERUN_TASKS" == true ]]; then
    bash "$HUB_DIR/scripts/spec-task.sh" list "$spec" > "$tmp/tasks.tsv" ||
      { echo 'floor gap: the task list could not be read' >&2; return 3; }
    while IFS=$'\t' read -r task state _ _; do
      [[ "$state" == "done" ]] || continue
      local cmd_line cmd_str repo_fp
      cmd_line="$(bash "$HUB_DIR/scripts/spec-task.sh" show "$spec" "$task" | awk '/\*Verify:\*/ {sub(/^.*\*Verify:\*[[:space:]]*/,""); print; exit}')"
      [[ "$cmd_line" == \`* ]] || continue
      cmd_str="${cmd_line#\`}"
      cmd_str="${cmd_str%%\`*}"
      [[ -n "$cmd_str" ]] || continue
      repo="$(vf_gate_task_repo "$spec" "$task" "$tmp/roots.nul")" || return 3
      repo_fp="$(vf_gate_repo_digest "$tmp/repo-digests" "$repo")" || return 3
      rc=0; vf_fast_run_check "$spec" "$repo" "$repo_fp" "$records" "task:$task" "$tmp/created-cache" "$summary_body" "$cmd_str" -- "$(command -v bash)" -o pipefail -c "$cmd_str" || rc=$?
      if (( rc != 0 )); then
        vf_fast_rollback_if_drifted "$spec" "$tmp/roots.nul" "$source" "$tmp/created-cache" "$tmp/drift"; return "$rc"
      fi
    done < "$tmp/tasks.tsv"
    rm -f "$tmp/tasks.tsv"
  fi
  # Fast deterministic static checkers (cached by combined tree fingerprint).
  IFS= read -r -d '' repo < "$tmp/roots.nul"
  for command in sdd-analyze spec-ac-coverage spec-evidence; do
    local args=("$(command -v bash)" "$HUB_DIR/scripts/$command.sh" "$spec")
    if [[ "$command" == spec-ac-coverage ]]; then while IFS= read -r -d '' v; do args+=(--root "$v"); done < "$tmp/roots.nul"; fi
    rc=0; vf_fast_run_check "$spec" "$repo" "$source" "$records" "checker:$command" "$tmp/created-cache" "$summary_body" "$command.sh" -- "${args[@]}" || rc=$?
    if (( rc != 0 )); then
      vf_fast_rollback_if_drifted "$spec" "$tmp/roots.nul" "$source" "$tmp/created-cache" "$tmp/drift"; return "$rc"
    fi
  done
  # Project gate_checks (full suite + static checks), once per unique tree state.
  if (( run_suite )); then
    root_index=0
    while IFS= read -r -d '' repo; do
      local repo_fp
      repo_fp="$(vf_gate_repo_digest "$tmp/repo-digests" "$repo")" || return 3
      vf_config "$repo/.specify/stack.yml" "" "$tmp/config-$root_index" || return 3
      while IFS= read -r -d '' kind && IFS= read -r -d '' check_stage && IFS= read -r -d '' command; do
        [[ "$kind" == gate_checks ]] || continue
        gate_total=$((gate_total+1))
        rc=0; vf_fast_run_check "$spec" "$repo" "$repo_fp" "$records" gate_check "$tmp/created-cache" "$summary_body" "$command" -- "$(command -v bash)" -o pipefail -c "$command" || rc=$?
        if (( rc != 0 )); then
          vf_fast_rollback_if_drifted "$spec" "$tmp/roots.nul" "$source" "$tmp/created-cache" "$tmp/drift"; return "$rc"
        fi
      done < "$tmp/config-$root_index/commands.nul"
      root_index=$((root_index+1))
    done < "$tmp/roots.nul"
    if (( gate_total > 0 )); then suite_status=ran
    else
      suite_status=none
      echo 'floor warning: no gate_checks configured in stack.yml; static checkers only' >&2
    fi
  else
    suite_status=deferred
  fi
  rm -f "$tmp/repo-digests"
  after="$(vf_fast_gate_fingerprint "$spec" "$tmp/roots.nul" "$tmp/after")" || return 3
  if [[ "$source" != "$after" ]]; then
    while IFS= read -r v; do [[ -z "$v" ]] || rm -f "$v"; done < "$tmp/created-cache"
    echo 'floor stale: source inputs changed during verification' >&2; return 3
  fi
  rm -f "$tmp/created-cache"
  id="FLOOR-${tmp##*.}"
  printf '%s\0' version 1 id "$id" kind floor stage "fast:$suite_status" start "$start" end "$(date -u +%Y-%m-%dT%H:%M:%SZ)" source "$source" exit 0 > "$tmp/meta.nul"
  {
    printf '%s mode=fast suite=%s source=%s exit=0\n' "$id" "$suite_status" "$source"
    cat "$summary_body"
  } > "$tmp/summary.txt"
  rm -f "$summary_body"
  vf_lock "$spec" || return 3
  vf_seal "$tmp" meta.nul commands.nul bindings.nul inputs.nul roots.nul || return 3
  final="${tmp%/*}/$id"
  vf_publish "$tmp" "$final" meta.nul commands.nul bindings.nul inputs.nul roots.nul || return 3
  # shellcheck disable=SC2034
  VF_GATE_STAGING=''
  printf '%s\n' "$id" > "$spec/notes/verification/floor-latest.tmp" && mv "$spec/notes/verification/floor-latest.tmp" "$spec/notes/verification/floor-latest" || return 3
  {
    printf '\n## GATE-FLOOR\n\nResult: %s (mode=fast, suite=%s); source: %s; exit: 0.\n\n```text\n' "$id" "$suite_status" "$source"
    cat "$final/summary.txt"
    printf '```\n'
  } >> "$spec/notes/evidence.md"
  vf_fast_prune_cache "$spec/notes/verification/fast-cache" 64
  vf_unlock
  local executed=0 reused=0 f=()
  while IFS= read -r -d '' v; do
    f+=("$v"); (( ${#f[@]} == 6 )) || continue
    if [[ "${f[5]}" == 1 ]]; then reused=$((reused+1)); else executed=$((executed+1)); fi
    f=()
  done < "$final/commands.nul"
  vf_bound_line "$VF_SUCCESS_BYTES" \
    "result=$id mode=fast suite=$suite_status source=$source exit=0 executed=$executed cache-hits=$reused summary=$final/summary.txt records=$final/commands.nul"
}

vf_fast_floor_validate() ( # <spec> <floor-id> [gate]
  local spec="$1" id="$2" gate="${3:-}" dir tmp source observed fstage
  [[ -n "$id" ]] || { echo "floor missing: run spec-gate.sh floor $spec${gate:+ --gate $gate} (or pass --ensure-floor)" >&2; return 3; }
  [[ "$id" =~ ^FLOOR-[A-Za-z0-9]+$ ]] || { echo "floor identity invalid: $id" >&2; return 3; }
  dir="$spec/notes/verification/floors/$id"
  vf_integrity "$dir" meta.nul commands.nul bindings.nul inputs.nul roots.nul || return 3
  vf_meta_load "$dir/meta.nul" 'version id kind stage start end source exit' || return 3
  [[ "$(vf_meta_get exit)" == 0 && "$(vf_meta_get id)" == "$id" ]] || return 3
  source="$(vf_meta_get source)"
  fstage="$(vf_meta_get stage)"
  if [[ "$gate" == reality-check && "$fstage" == fast:deferred ]]; then
    echo "floor suite deferred: run spec-gate.sh floor $spec --gate reality-check before reality-check" >&2
    return 3
  fi
  tmp="$(mktemp -d "$spec/notes/verification/floor-check.XXXXXX")" || return 3
  trap 'rm -rf "$tmp"' EXIT
  vf_gate_roots "$spec" "$tmp/roots" || return 3
  cmp -s "$tmp/roots" "$dir/roots.nul" || return 3
  observed="$(vf_fast_gate_fingerprint "$spec" "$tmp/roots" "$tmp/inputs")" || return 3
  [[ "$source" == "$observed" ]] || { echo 'floor stale: refresh floor for current inputs' >&2; return 3; }
  printf '%s\n' "$source"
)

vf_fast_checkpoint() { # <spec> <stage>
  local spec="$1" stage="$2" tmp repo source after kind check_stage command index=0 id final commands=0 start v executed=0 reused=0 f=() summary_body rc=0
  start="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  spec="$(cd "$spec" && pwd -P)" || return 3
  mkdir -p "$spec/notes/verification/checkpoints" || return 3
  tmp="$(mktemp -d "$spec/notes/verification/checkpoints/.checkpoint.XXXXXX")" || return 3
  # shellcheck disable=SC2034
  VF_GATE_STAGING="$tmp"
  summary_body="$tmp/summary.body"; : > "$summary_body"
  : > "$tmp/commands.nul"; : > "$tmp/bindings.nul"; : > "$tmp/coverage.nul"; : > "$tmp/created-cache"
  vf_gate_roots "$spec" "$tmp/roots.nul" || return 3
  # Check first if any repo actually configures commands for this stage.
  while IFS= read -r -d '' repo; do
    vf_config "$repo/.specify/stack.yml" "" "$tmp/config-$index" || return 3
    while IFS= read -r -d '' kind && IFS= read -r -d '' check_stage && IFS= read -r -d '' command; do
      [[ "$kind" == checkpoints && "$check_stage" == "$stage" ]] && commands=$((commands+1))
    done < "$tmp/config-$index/commands.nul"
    index=$((index+1))
  done < "$tmp/roots.nul"
  if (( commands == 0 )); then
    rm -rf "$tmp"
    # shellcheck disable=SC2034
    VF_GATE_STAGING=''
    printf 'checkpoint=skipped mode=%s stage=%s reason=no-stage-commands\n' "$VF_POLICY_MODE" "$stage"
    return 0
  fi
  source="$(vf_fast_gate_fingerprint "$spec" "$tmp/roots.nul" "$tmp/inputs.nul" "$tmp/repo-digests")" || return 3
  index=0
  while IFS= read -r -d '' repo; do
    local repo_fp
    repo_fp="$(vf_gate_repo_digest "$tmp/repo-digests" "$repo")" || return 3
    while IFS= read -r -d '' kind && IFS= read -r -d '' check_stage && IFS= read -r -d '' command; do
      [[ "$kind" == checkpoints && "$check_stage" == "$stage" ]] || continue
      rc=0; vf_fast_run_check "$spec" "$repo" "$repo_fp" "$tmp/commands.nul" checkpoint "$tmp/created-cache" "$summary_body" "$command" -- "$(command -v bash)" -o pipefail -c "$command" || rc=$?
      if (( rc != 0 )); then
        vf_fast_rollback_if_drifted "$spec" "$tmp/roots.nul" "$source" "$tmp/created-cache" "$tmp/drift"; return "$rc"
      fi
    done < "$tmp/config-$index/commands.nul"
    index=$((index+1))
  done < "$tmp/roots.nul"
  rm -f "$tmp/repo-digests"
  after="$(vf_fast_gate_fingerprint "$spec" "$tmp/roots.nul" "$tmp/after")" || return 3
  if [[ "$source" != "$after" ]]; then
    while IFS= read -r v; do [[ -z "$v" ]] || rm -f "$v"; done < "$tmp/created-cache"
    echo 'checkpoint inputs changed during execution' >&2; return 3
  fi
  rm -f "$tmp/created-cache"
  id="CHECKPOINT-${tmp##*.}"
  printf '%s\0' version 1 id "$id" kind checkpoint stage "$stage" start "$start" end "$(date -u +%Y-%m-%dT%H:%M:%SZ)" source "$source" exit 0 > "$tmp/meta.nul"
  {
    printf '%s mode=%s stage=%s source=%s exit=0\n' "$id" "$VF_POLICY_MODE" "$stage" "$source"
    cat "$summary_body"
  } > "$tmp/summary.txt"
  rm -f "$summary_body"
  vf_lock "$spec" || return 3
  vf_seal "$tmp" meta.nul commands.nul bindings.nul inputs.nul roots.nul coverage.nul || return 3
  final="${tmp%/*}/$id"
  vf_publish "$tmp" "$final" meta.nul commands.nul bindings.nul inputs.nul roots.nul coverage.nul || return 3
  # shellcheck disable=SC2034
  VF_GATE_STAGING=''
  vf_unlock
  while IFS= read -r -d '' v; do
    f+=("$v"); (( ${#f[@]} == 6 )) || continue
    if [[ "${f[5]}" == 1 ]]; then reused=$((reused+1)); else executed=$((executed+1)); fi
    f=()
  done < "$final/commands.nul"
  vf_bound_line "$VF_SUCCESS_BYTES" \
    "result=$id mode=$VF_POLICY_MODE stage=$stage source=$source exit=0 executed=$executed cache-hits=$reused summary=$final/summary.txt records=$final/commands.nul"
}

# Validate that a Reality-Check READY report in fast mode covers EVERY AC-###
# declared in spec.md and has no FAIL/MISSING/unrecognized/empty rows.
vf_fast_matrix_check() ( # <spec> <report>
  local spec="$1" report="$2" acs ac present
  acs="$(vf_ids 'AC-[0-9]{3}' "$spec/spec.md")" || return 3
  present="$(awk -F '|' "$_VF_AWK_FENCE"'
    { q = vf_quoted($0) }
    !q && /^\|[[:space:]]*AC-[0-9][0-9][0-9][[:space:]]*\|/ {
      id=$2; gsub(/^[[:space:]]+|[[:space:]]+$/,"",id)
      ev=$4; gsub(/^[[:space:]]+|[[:space:]]+$/,"",ev)
      v=$6; gsub(/^[[:space:]]+|[[:space:]]+$/,"",v)
      if (v=="FAIL" || v=="MISSING") { print "ERR:matrix: READY contains unsupported row (" id "=" v ")" > "/dev/stderr"; bad=1 }
      else if (v!="PASS" && v !~ /^carried \(round [1-9][0-9]*\)$/) { print "ERR:matrix: READY has unrecognized verdict for " id ": " v > "/dev/stderr"; bad=1 }
      if (ev=="") { print "ERR:matrix: READY has empty evidence for " id > "/dev/stderr"; bad=1 }
      print id
    }
    END { if (bad) exit 3 }
  ' "$report")" || return 3
  for ac in $acs; do
    if ! printf '%s\n' "$present" | grep -Fx -- "$ac" >/dev/null 2>&1; then
      echo "matrix: READY missing $ac" >&2
      return 3
    fi
  done
)

vf_fast_round() { # <spec> <gate> [--ensure-floor [--force-suite] | --floor id | --complete file | --reconcile file]
  local spec="$1" gate="$2"; shift 2
  local mode=reserve floor='' report='' ensure_floor=0 force_suite=0 tmp next pending='' ledger source reserved n verdict report_time combined digest summary_path=''
  vf_is_gate "$gate" || return 2
  while (( $# )); do
    case "$1" in
      --floor) [[ $# -ge 2 && -z "$floor" && "$mode" == reserve ]] || return 2; floor="$2"; shift 2;;
      --ensure-floor) [[ "$mode" == reserve ]] || return 2; ensure_floor=1; shift;;
      --force-suite) [[ "$mode" == reserve ]] || return 2; force_suite=1; shift;;
      --complete|--reconcile) [[ $# -eq 2 && "$mode" == reserve && -z "$floor" && "$ensure_floor" == 0 && "$force_suite" == 0 ]] || return 2; mode="${1#--}"; report="$2"; shift 2;;
      *) return 2;;
    esac
  done
  [[ "$force_suite" == 0 || "$ensure_floor" == 1 ]] || return 2
  spec="$(cd "$spec" && pwd -P)" || return 3
  [[ "$VF_POLICY_MODE" != off && "$VF_POLICY_FLOOR" != off ]] || vf_off_check "$spec" || return 3

  # When --ensure-floor is requested in fast mode (before acquiring vf_lock),
  # reuse a valid current floor or run vf_fast_floor automatically.
  if [[ "$mode" == reserve && "$ensure_floor" == 1 && "$VF_POLICY_MODE" != off && "$VF_POLICY_FLOOR" != off ]]; then
    local existing_floor='' floor_out='' floor_rc=0
    existing_floor="$(cat "$spec/notes/verification/floor-latest" 2>/dev/null || true)"
    if [[ "$force_suite" == 1 || -z "$existing_floor" ]] || ! vf_fast_floor_validate "$spec" "$existing_floor" "$gate" >/dev/null 2>&1; then
      floor_out="$(vf_fast_floor "$spec" "$gate" "$force_suite")" || floor_rc=$?
      if (( floor_rc != 0 )); then
        [[ -z "$floor_out" ]] || printf '%s\n' "$floor_out"
        return "$floor_rc"
      fi
    fi
  fi

  vf_lock "$spec" || return 3
  mkdir -p "$spec/notes/verification/rounds/$gate" || return 3
  tmp="$(mktemp -d "$spec/notes/verification/round-check.XXXXXX")" || return 3
  # shellcheck disable=SC2034
  VF_STAGING="$tmp"
  vf_fast_round_history "$spec" "$gate" || return 3
  for ledger in "$spec/notes/verification/rounds/$gate"/ROUND-*; do
    [[ -d "$ledger" ]] || continue
    vf_integrity "$ledger" meta.nul || return 3
    if [[ ! -f "$ledger/report.sha256" ]]; then
      [[ -z "$pending" ]] || { echo 'round recovery: multiple pending reservations' >&2; return 3; }
      pending="$ledger"
    fi
  done
  if [[ "$mode" == reserve ]]; then
    [[ -z "$pending" ]] || { echo 'round recovery: interrupted invocation; use --complete or --reconcile before another invocation' >&2; return 3; }
    next=$((VF_ROUND_LAST+1))
    if (( VF_POLICY_ROUND_CAP > 0 && next > VF_POLICY_ROUND_CAP )); then
      vf_round_authorized "$spec" "$gate" "$next" "$VF_ROUND_TIME" || {
        echo "Suggested next: sweep sibling sites of recurring classes; obtain scoped user authorization." >&2
        return 4
      }
    fi
    if [[ "$VF_POLICY_MODE" == off || "$VF_POLICY_FLOOR" == off ]]; then
      floor='FLOOR-skipped'
      source="$(vf_git -C "$spec" rev-parse --verify HEAD 2>/dev/null || echo 'none')"
    else
      [[ -n "$floor" ]] || floor="$(cat "$spec/notes/verification/floor-latest" 2>/dev/null || true)"
      source="$(vf_fast_floor_validate "$spec" "$floor" "$gate")" || return 3
      if [[ -f "$spec/notes/verification/floors/$floor/summary.txt" ]]; then
        summary_path="$spec/notes/verification/floors/$floor/summary.txt"
      fi
    fi
    reserved="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    mkdir "$tmp/reservation" || return 3
    printf '%s\0' version 1 gate "$gate" round "$next" floor "$floor" source "$source" reserved "$reserved" > "$tmp/reservation/meta.nul"
    vf_seal "$tmp/reservation" meta.nul || return 3
    ledger="$spec/notes/verification/rounds/$gate/.reservation-${tmp##*.}"
    mv "$tmp/reservation" "$ledger" || return 3
    vf_publish "$ledger" "$spec/notes/verification/rounds/$gate/ROUND-$next" meta.nul || return 3
    printf 'round=%s gate=%s mode=%s source=%s floor=%s reserved=%s%s\n' \
      "$next" "$gate" "$VF_POLICY_MODE" "$source" "$floor" "$reserved" "${summary_path:+ summary=$summary_path}"
    return 0
  fi
  [[ -n "$pending" && -f "$report" ]] || { echo 'round completion: pending reservation and returned report required' >&2; return 3; }
  vf_meta_load "$pending/meta.nul" 'version gate round floor source reserved' || return 3
  n="$(vf_meta_get round)"; floor="$(vf_meta_get floor)"; source="$(vf_meta_get source)"; reserved="$(vf_meta_get reserved)"
  [[ "$(vf_meta_get version)" == 1 && "$(vf_meta_get gate)" == "$gate" && "$n" =~ ^[1-9][0-9]*$ && "${pending##*/}" == "ROUND-$n" ]] || return 3
  verdict="$(awk "$_VF_AWK_FENCE"'
    { q = vf_quoted($0) }
    !q && /^\*\*Verdict:\*\*[[:space:]]*/ { v=$0; sub(/^\*\*Verdict:\*\*[[:space:]]*/,"",v); sub(/[[:space:]]+$/,"",v); print v; exit }
  ' "$report")" || return 3
  if [[ "$gate" == opponent ]]; then
    case "$verdict" in CLEARED|CHALLENGED|BLOCKED) ;; *) echo "round completion: invalid opponent verdict: ${verdict:-<missing>}" >&2; return 3;; esac
  else
    case "$verdict" in READY|'NEEDS WORK'|FAILED) ;; *) echo "round completion: invalid reality-check verdict: ${verdict:-<missing>}" >&2; return 3;; esac
    if [[ "$verdict" == READY ]]; then
      vf_fast_matrix_check "$spec" "$report" || return 3
    fi
  fi
  report_time="$(awk "$_VF_AWK_FENCE"'
    { q = vf_quoted($0) }
    !q && /^\*\*Timestamp:\*\*[[:space:]]*/ { v=$0; sub(/^\*\*Timestamp:\*\*[[:space:]]*/,"",v); sub(/[[:space:]]+$/,"",v); print v; exit }
  ' "$report")"
  if [[ -z "$report_time" ]] || ! vf_utc_valid "$report_time"; then
    report_time="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fi
  if [[ "$VF_POLICY_MODE" != off && "$VF_POLICY_FLOOR" != off ]]; then
    if [[ "$mode" != reconcile || ( "$verdict" != BLOCKED && "$verdict" != FAILED ) ]]; then
      [[ "$(vf_fast_floor_validate "$spec" "$floor" "$gate")" == "$source" ]] || return 3
    fi
  fi
  combined="$tmp/combined.md"
  : > "$combined"
  if [[ -f "$spec/notes/$gate.md" ]]; then
    cat "$spec/notes/$gate.md" > "$combined"
    printf '\n' >> "$combined"
  fi
  if ! grep -qE "^## Round $n$" "$report"; then
    printf '## Round %s\n' "$n" >> "$combined"
  fi
  cat "$report" >> "$combined"
  digest="$(vf_hash "$report")" || return 3
  printf '%s\0' round "$n" timestamp "$report_time" source "$source" floor "$floor" verdict "$verdict" > "$pending/completed.nul.tmp" \
    && mv "$pending/completed.nul.tmp" "$pending/completed.nul" || return 3
  mv "$combined" "$spec/notes/$gate.md" || return 3
  printf '%s\n' "$digest" > "$pending/report.sha256.tmp" && mv "$pending/report.sha256.tmp" "$pending/report.sha256" || return 3
  printf 'round completed gate=%s round=%s verdict=%s report=%s\n' "$gate" "$n" "$verdict" "$digest"
}

# Fast-mode release guard for spec-pr.sh: verifies no unresolved gate reservations,
# a current full-suite fast floor (not deferred), sealed CLEARED/READY gate rounds
# matching the current HEAD source digest, and a clean committed HEAD.
vf_fast_release_check() ( # <spec> <repo> <head>
  local spec="$1" repo="$2" head="$3" tmp gate ledger floor head_source expected_verdict path record own fold=0
  vf_policy "$spec" "$repo" || return 3
  [[ "$VF_POLICY_FLOOR" != off ]] || return 0
  vf_writer_init; vf_lock "$spec" || return 3
  tmp="$(mktemp -d "$spec/notes/verification/release.XXXXXX")" || return 3
  # shellcheck disable=SC2034
  VF_STAGING="$tmp"
  floor="$(cat "$spec/notes/verification/floor-latest" 2>/dev/null || true)"
  [[ -n "$floor" ]] || { echo 'release: no current fast floor; run spec-gate.sh floor before publishing' >&2; return 3; }
  head_source="$(vf_fast_floor_validate "$spec" "$floor" reality-check)" || return 3
  for gate in $VF_GATES; do
    if [[ "$gate" == opponent ]]; then expected_verdict=CLEARED; else expected_verdict=READY; fi
    local latest_n=0 latest_dir=''
    for ledger in "$spec/notes/verification/rounds/$gate"/ROUND-*; do
      [[ -e "$ledger" || -L "$ledger" ]] || continue
      [[ -d "$ledger" && ! -L "$ledger" && -f "$ledger/report.sha256" && ! -L "$ledger/report.sha256" &&
         "${ledger##*/}" =~ ^ROUND-([1-9][0-9]{0,8})$ ]] || {
        echo "release: unresolved $gate reservation" >&2; return 3; }
      vf_integrity "$ledger" meta.nul || return 3
      if (( BASH_REMATCH[1] > latest_n )); then
        latest_n="${BASH_REMATCH[1]}"
        latest_dir="$ledger"
      fi
    done
    if (( latest_n == 0 )) || [[ ! -f "$latest_dir/completed.nul" ]]; then
      echo "release: latest $gate round must be sealed with $expected_verdict for current HEAD" >&2; return 3
    fi
    vf_meta_load "$latest_dir/completed.nul" 'round timestamp source floor verdict' || return 3
    local r_verdict r_source
    r_verdict="$(vf_meta_get verdict)"
    r_source="$(vf_meta_get source)"
    if [[ "$r_verdict" != "$expected_verdict" ]]; then
      echo "release: latest $gate round ($latest_n) verdict is '${r_verdict:-missing}', expected $expected_verdict" >&2; return 3
    fi
    if [[ "$r_source" != "$head_source" ]]; then
      echo "release: latest $gate round ($latest_n) reviewed stale source; re-run $gate for current HEAD" >&2; return 3
    fi
  done
  ! vf_case_folds "$spec" || fold=1
  own="$(vf_bookkeeping_anchor "$spec" "$repo" "$fold")"
  vf_git -C "$repo" diff --cached --name-only -z --no-renames "$head" > "$tmp/staged" || return 3
  while IFS= read -r -d '' path; do printf 'M  %s\0' "$path"; done < "$tmp/staged" > "$tmp/dirty" || return 3
  (
    vf_git_local_unset || exit 3
    export GIT_INDEX_FILE="$tmp/index"
    git -c core.sparseCheckout=false -C "$repo" read-tree "$head" &&
      git -c core.fsmonitor=false -c core.fileMode=true -C "$repo" status --porcelain=v1 -z --no-renames --untracked-files=all --ignore-submodules=none
  ) >> "$tmp/dirty" || return 3
  while IFS= read -r -d '' record; do
    path="${record:3}"
    vf_bookkeeping_path "$path" "$own" "$fold" && continue
    vf_run_ledger_path "$path" && continue
    if [[ -n "$own" && "${record:0:2}" == ' M' && "$path" == "$own/STATUS.md" && -f "$repo/$path" && ! -L "$repo/$path" ]]; then
      if [[ "$(vf_git -C "$repo" ls-tree "$head" -- "$path")" == '100644 blob '* && ! -x "$repo/$path" ]]; then
        vf_git -C "$repo" show "$head:$path" > "$tmp/committed" || return 3
        vf_semantic_file "$path" "$tmp/committed" "$tmp/before" && vf_semantic_file "$path" "$repo/$path" "$tmp/after" || return 3
        cmp -s "$tmp/before" "$tmp/after" && continue
      fi
    fi
    echo "release: commit reviewed changes in $path before publishing" >&2; return 3
  done < "$tmp/dirty"
)

# Lightweight FM/INV planning-rigor check for fast-mode specs.
# If plan.md authors FM-### / INV-### rows, validates IDs, non-placeholder
# coverage, and (in tasks phase) cross-references against tasks.md without
# requiring strict verification_contract: 1 runtime ceremony.
# Emits `error: ...` / `warning: ...` to stderr; exit 0 clean, 1 errors found.
vf_fast_bindings_check() ( # <spec-dir> <plan|tasks>
  local phase="$2" plan="$1/plan.md" tasks="$1/tasks.md"
  local plan_ids dup id task_ids
  [[ -f "$plan" ]] || return 0
  plan_ids="$(awk "$_VF_AWK_FENCE"'
    { q = vf_quoted($0) }
    !q && /^\|[[:space:]]*(FM|INV)-[0-9][0-9][0-9][[:space:]]*\|/ {
      split($0, c, /\|/)
      id = c[2]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", id)
      print id
    }
  ' "$plan")"
  [[ -n "$plan_ids" ]] || return 0
  local bad=0
  dup="$(printf '%s\n' "$plan_ids" | LC_ALL=C sort | uniq -d)"
  if [[ -n "$dup" ]]; then
    while IFS= read -r id; do
      [[ -n "$id" ]] || continue
      printf 'error: plan.md defines duplicate %s\n' "$id" >&2
      bad=1
    done <<< "$dup"
  fi
  # Check placeholder cells in authored FM/INV rows.
  if ! awk -F '|' "$_VF_AWK_FENCE"'
    { q = vf_quoted($0) }
    !q && /^\|[[:space:]]*(FM|INV)-[0-9][0-9][0-9][[:space:]]*\|/ {
      id=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", id)
      for (i=3; i<NF; i++) {
        v=tolower($i); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        if (v=="" || v=="todo" || v=="tbd" || v=="tbc" || v=="placeholder" || v ~ /^<.*>$/) {
          printf "error: plan.md %s row contains placeholder or empty cell\n", id > "/dev/stderr"
          bad=1
        }
      }
    }
    END { if (bad) exit 1 }
  ' "$plan"; then
    bad=1
  fi
  if [[ "$phase" == tasks && -f "$tasks" ]]; then
    task_ids="$(vf_ids '(FM|INV)-[0-9]{3}' "$tasks")" || return 1
    while IFS= read -r id; do
      [[ -n "$id" ]] || continue
      if ! printf '%s\n' "$task_ids" | grep -Fx -- "$id" >/dev/null 2>&1; then
        printf 'error: plan.md %s is not referenced by any task in tasks.md\n' "$id" >&2
        bad=1
      fi
    done < <(printf '%s\n' "$plan_ids" | LC_ALL=C sort -u)
    while IFS= read -r id; do
      [[ -n "$id" ]] || continue
      if ! printf '%s\n' "$plan_ids" | grep -Fx -- "$id" >/dev/null 2>&1; then
        printf 'error: tasks.md references %s which is not defined in plan.md\n' "$id" >&2
        bad=1
      fi
    done <<< "$task_ids"
  fi
  (( bad == 0 ))
)
