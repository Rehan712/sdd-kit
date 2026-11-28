#!/usr/bin/env bash
# spec-run.sh — run a task's acceptance check FOR REAL, capture the output, and
# tick the box from that captured run. Evidence becomes the RECORD of an
# execution, not a string a model typed.
#
# The gap this closes: spec-task.sh records whatever --evidence string it is
# handed; nothing forces that string to describe a command that actually ran. A
# model can write `bun test → 14 passed` without running anything, and only the
# (late, model-run) reality-check gate might catch it. spec-run.sh executes the
# command itself, captures stdout+stderr+exit code+a content hash into
# notes/evidence.md under `## T### — <timestamp>`, and ONLY on exit 0 hands
# spec-task.sh an evidence line quoting the real output. A ticked box then traces
# to a run that happened — for every acceptance check the tooling can execute.
# (Deploy-only / screenshot ACs stay honestly UNVERIFIABLE and are ticked by
# hand via spec-task.sh, as before.)
#
# Usage:
#   spec-run.sh <spec-dir> T### -- <command> [args...]
#   spec-run.sh <spec-dir> T### --key 'passed' -- bun test        # pick the evidence line
#   spec-run.sh <spec-dir> T### --cwd <dir>    -- <command>       # run somewhere else
#   spec-run.sh <spec-dir> T### --no-tick      -- <command>       # capture only, don't tick
#   spec-run.sh <spec-dir> T### --from-task --no-tick --summary
#   spec-run.sh <spec-dir> T### --from-task --no-tick --summary --return
#   spec-run.sh --help
#
# --return: on a passing capture, print the complete Verification-Return block
# (task, capture ID, canonical summary, every required FM/INV mapping from the
# task's bindings) instead of the bare summary line — the worker returns it
# as printed, and `spec-gate.sh accept` still validates every field.
#
# Everything after `--` is the command, executed as-is (no shell re-parsing).
# Default cwd is the caller's cwd — in /sdd:implement that is the worktree root.
# The evidence line quotes the last non-empty output line (or the --key match);
# the full run always lands in notes/evidence.md regardless.
#
# Exit: 0 = command passed and box ticked (or captured with --no-tick);
#       the command's own non-zero code when it fails (box left untouched, the
#       failed run still recorded); 2 = usage; 3 = tick refused by spec-task.sh.

set -uo pipefail

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"
# The kernel pins the harness's own parsing to LC_ALL=C when it loads, so it
# loads before any program reads a byte of the spec (O-017).
. "$HUB_DIR/scripts/verification-lib.sh"
SPEC_TASK="$HUB_DIR/scripts/spec-task.sh"

usage() { usage_from_header "$0"; exit 0; }

# --- arg parse: flags + positionals before `--`, command after -------------
KEY=""
RUN_CWD=""
NO_TICK=0
SUMMARY=0
RETURN=0
FROM_TASK=0
ARGS=()
CMD=()
seen_ddash=0
while (( $# )); do
  if (( seen_ddash )); then CMD+=("$1"); shift; continue; fi
  case "$1" in
    --help|-h) usage ;;
    --) seen_ddash=1 ;;
    --key)   shift; KEY="${1:?--key needs a pattern}" ;;
    --cwd)   shift; RUN_CWD="${1:?--cwd needs a directory}" ;;
    --no-tick) NO_TICK=1 ;;
    --summary) SUMMARY=1 ;;
    --return) RETURN=1 ;;
    --from-task) FROM_TASK=1 ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done

SPEC_DIR="${ARGS[0]:-}"
TASK_ID="${ARGS[1]:-}"
[[ -z "$SPEC_DIR" || -z "$TASK_ID" ]] && { usage_from_header "$0" >&2; exit 2; }
(( seen_ddash || FROM_TASK )) || { echo "no command — put the acceptance command after \`--\`" >&2; exit 2; }
(( ${#CMD[@]} || FROM_TASK )) || { echo "empty command after \`--\`" >&2; exit 2; }
[[ -d "$SPEC_DIR" ]] || { echo "not a directory: $SPEC_DIR" >&2; exit 2; }
SPEC_DIR="$(cd "$SPEC_DIR" && pwd)"
TASKS="$SPEC_DIR/tasks.md"
[[ -f "$TASKS" ]] || { echo "no tasks.md in $SPEC_DIR" >&2; exit 1; }
grep -qE "\*\*$TASK_ID\*\*" "$TASKS" || { echo "task $TASK_ID not found in $TASKS" >&2; exit 1; }

RUN_CWD="${RUN_CWD:-$PWD}"
[[ -d "$RUN_CWD" ]] || { echo "--cwd is not a directory: $RUN_CWD" >&2; exit 2; }

# Versioned strict capture path vs fast/off lightweight path.
# vf_policy validates verification_contract first (fail closed on malformed keys).
vf_policy "$SPEC_DIR" "$RUN_CWD" || exit 3
contract="$VF_POLICY_CONTRACT"
if [[ "$VF_POLICY_MODE" == strict ]] || { [[ "$VF_POLICY_EXPLICIT" == 0 ]] && (( RETURN || SUMMARY || FROM_TASK )); }; then
  (( FROM_TASK == 0 || ${#CMD[@]} == 0 )) || { echo '--from-task and explicit command are exclusive' >&2; exit 2; }
  vf_writer_init
  mkdir -p "$SPEC_DIR/notes/verification" || exit 3
  binding="$(mktemp "$SPEC_DIR/notes/verification/bindings.XXXXXX")" || exit 3
  vf_binding_snapshot "$SPEC_DIR" "$binding" || exit 3
  policy=never
  if [[ "$contract" == 1 || "$VF_POLICY_MODE" == strict ]]; then
    vf_task_info "$binding" "$TASK_ID" || exit 3
    policy="${VF_TASK[10]:-never}"
  fi
  if (( RETURN )); then
    [[ ( "$contract" == 1 || "$VF_POLICY_MODE" == strict ) && "${VF_TASK[5]}" != manual ]] || { echo '--return needs an automated versioned task' >&2; exit 3; }
  fi
  if (( FROM_TASK )); then
    [[ ( "$contract" == 1 || "$VF_POLICY_MODE" == strict ) && "${VF_TASK[5]}" != manual ]] || { echo '--from-task needs an automated versioned task' >&2; exit 3; }
    CMD=("$(command -v bash)" -o pipefail -c "$VF_TASK_COMMAND")
  fi
  VF_KEY_PATTERN="$KEY" VF_NO_TICK="$NO_TICK"
  display=always
  if (( SUMMARY )); then display=quiet; elif (( RETURN )); then display=failure; fi
  vf_capture "$SPEC_DIR" "$binding" "$RUN_CWD" "$policy" "$display" -- "${CMD[@]}"
  rc=$?
  [[ -n "${VF_CAPTURE_DIR:-}" ]] || { rm -f "$binding"; exit "$rc"; }
  if (( RETURN && rc == 0 )); then
    # The block the worker returns, built from the capture and the task's
    # bindings (FM/INV id + test locator) rather than typed by a model.
    printf 'Verification-Return: 1\nTask: %s\nCaptures: %s\nSummary: %s\n' \
      "$TASK_ID" "${VF_CAPTURE_DIR##*/}" "$(cat "$VF_CAPTURE_DIR/summary.txt")"
    rows="$(f=(); while IFS= read -r -d '' v; do
      f+=("$v"); (( ${#f[@]} == 12 )) || continue
      [[ "${f[0]}" == binding && "${f[2]}" == "$TASK_ID" ]] && printf '%s, %s, %s\n' "${f[1]}" "${f[7]}" "${VF_CAPTURE_DIR##*/}"
      f=()
    done < "$binding" | LC_ALL=C sort -u)"
    if [[ -n "$rows" ]]; then printf 'Failure modes:\n%s\n' "$rows"; else printf 'Failure modes: none\n'; fi
  elif (( SUMMARY )); then
    if (( rc )); then vf_summary "$VF_CAPTURE_DIR" failure; else cat "$VF_CAPTURE_DIR/summary.txt"; fi
  else
    cat "$VF_CAPTURE_DIR/summary.txt"
  fi
  rm -f "$binding"
  (( rc == 0 )) || exit "$rc"
  if (( ! NO_TICK )); then
    echo 'captured; invoker must validate a return with spec-gate accept before ticking' >&2
  fi
  exit 0
fi

# In fast / off modes, --from-task extracts the task's backticked *Verify:*
# command directly without running full repository snapshots.
if (( FROM_TASK )); then
  (( ${#CMD[@]} == 0 )) || { echo '--from-task and explicit command are exclusive' >&2; exit 2; }
  verify_line="$("$SPEC_TASK" show "$SPEC_DIR" "$TASK_ID" | awk '/\*Verify:\*/ {sub(/^.*\*Verify:\*[[:space:]]*/,""); print; exit}')"
  if [[ "$verify_line" != \`* ]]; then
    echo "--from-task needs a backtick-delimited *Verify:* command on $TASK_ID" >&2; exit 3
  fi
  verify_cmd="${verify_line#\`}"
  verify_cmd="${verify_cmd%%\`*}"
  [[ -n "$verify_cmd" ]] || { echo "--from-task found an empty *Verify:* command on $TASK_ID" >&2; exit 3; }
  CMD=("$(command -v bash)" -o pipefail -c "$verify_cmd")
fi

# --- hashing (BSD + GNU safe): shasum -a 256, then sha256sum, then cksum ----
hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print "sha256:" substr($1,1,12)}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print "sha256:" substr($1,1,12)}'
  else
    cksum "$1" | awk '{print "cksum:" $1}'
  fi
}

# --- run, capturing combined output; keep the real exit code ----------------
full="$(vf_full_captures "$RUN_CWD")" || exit 3
vf_writer_init
out_dir="$(mktemp -d "${TMPDIR:-/tmp}/spec-run.XXXXXX")" || exit 1
VF_STAGING="$out_dir"
out="$out_dir/out"

printf -v cmd_str '%s ' "${CMD[@]}"; cmd_str="${cmd_str% }"   # display form

ts="$(date +%Y-%m-%dT%H:%M:%S)"
if (( ! SUMMARY && ! RETURN )); then
  echo "\$ $cmd_str" >&2
fi
# No `set -e` in this script, so a non-zero command does not abort us — we want
# its exit code. Not a pipeline, so pipefail is irrelevant here.
( cd "$RUN_CWD" && vf_caller_locale && "${CMD[@]}" ) >"$out" 2>&1
rc=$?

# Echo the captured output so the operator sees exactly what ran (unless --summary/--return).
if (( ! SUMMARY && ! RETURN )); then
  cat "$out" >&2
fi

digest="$(hash_file "$out")"
# Key line for the one-line evidence: --key match (last), else last non-empty line.
if [[ -n "$KEY" ]]; then
  keyline="$(grep -E -- "$KEY" "$out" | tail -1 || true)"
fi
[[ -z "${keyline:-}" ]] && keyline="$(awk 'NF{last=$0} END{print last}' "$out")"
keyline="$(printf '%s' "$keyline" | sed -E 's/[[:cntrl:]]//g; s/^[[:space:]]+//; s/[[:space:]]+$//')"
[[ -z "$keyline" ]] && keyline="(no output)"
if [[ "$full" == false ]]; then keyline="${keyline:0:450}"; fi

# Record fast-mode receipt when returning a worker block (or always in fast mode for audit).
receipt_id=''
if (( RETURN )); then
  vf_fast_record_receipt "$SPEC_DIR" "$TASK_ID" "$rc" "$cmd_str" "$keyline" "$digest" "$ts" || { rm -f "$out"; exit 3; }
  receipt_id="$VF_FAST_RECEIPT_ID"
fi

# --- append the record to notes/evidence.md under lock ---------------------
notes="$SPEC_DIR/notes"
mkdir -p "$notes"
evfile="$notes/evidence.md"
vf_fast_lock "$SPEC_DIR" || { rm -f "$out"; exit 3; }
[[ -f "$evfile" ]] || printf '# Evidence log\n\nCaptured acceptance runs, appended by `spec-run.sh`. One block per run.\n' > "$evfile"
{
  printf '\n## %s — %s\n\n' "$TASK_ID" "$ts"
  printf -- '- **Command:** `%s`\n' "$cmd_str"
  printf -- '- **Cwd:** %s\n' "$RUN_CWD"
  printf -- '- **Exit:** %s\n' "$rc"
  [[ -z "$receipt_id" ]] || printf -- '- **Receipt:** %s\n' "$receipt_id"
  printf -- '- **Captured:** %s · %s (over full output)\n\n' "$ts" "$digest"
  printf '```text\n'
  if [[ "$full" == true ]]; then cat "$out"
  elif (( rc )); then vf_diagnostics "$out"
  else printf '%s\n' "$keyline"; fi
  printf '```\n'
} >> "$evfile"
vf_fast_unlock

if (( RETURN && rc == 0 )); then
  printf 'Verification-Return: fast\nTask: %s\nReceipt: %s\nCommand: %s\nKey: %s\nDigest: %s\n' \
    "$TASK_ID" "$receipt_id" "$cmd_str" "$keyline" "$digest"
  rm -f "$out"
  if (( ! NO_TICK )); then
    echo 'captured; invoker must validate a return with spec-gate accept before ticking' >&2
  fi
  exit 0
fi

if (( SUMMARY || RETURN )); then
  vf_bound_line "$VF_SUCCESS_BYTES" \
    "task=$TASK_ID mode=$VF_POLICY_MODE exit=$rc key=$(printf '%s' "$keyline" | vf_escape | head -c 450) digest=$digest evidence=notes/evidence.md"
  if (( rc != 0 )); then
    vf_diagnostics "$out"
    rm -f "$out"
    exit "$rc"
  fi
  rm -f "$out"
  if (( ! NO_TICK )); then
    evidence="$cmd_str → $keyline (see notes/evidence.md)"
    "$SPEC_TASK" "done" "$SPEC_DIR" "$TASK_ID" --evidence "$evidence" >/dev/null
  fi
  exit 0
fi

rm -f "$out"
echo "recorded $TASK_ID run (exit $rc, $digest) → ${evfile/#$HOME/~}" >&2

# --- verdict ----------------------------------------------------------------
if (( rc != 0 )); then
  echo "✗ $TASK_ID acceptance FAILED (exit $rc) — box left unticked; failed run recorded" >&2
  exit "$rc"
fi

if (( NO_TICK )); then
  echo "✓ $TASK_ID acceptance passed (--no-tick: not ticking)" >&2
  exit 0
fi

evidence="$cmd_str → $keyline (see notes/evidence.md)"
"$SPEC_TASK" "done" "$SPEC_DIR" "$TASK_ID" --evidence "$evidence"
