#!/usr/bin/env bash
# sdd-audit.sh — deterministic harness and prompt anti-pattern auditor.
#
# Scans the SDD kit (--kit: skills and their references, agents, templates, the
# constitution and the model policy) or a project's instruction surface for harness
# anti-patterns that hobble frontier models (boosters, reasoning scaffolds,
# verification rituals, standing delegation mandates, retired model fossils,
# oversized skills >24 KB, and banned-phrase output rules) while preserving
# load-bearing controls (frontmatter trigger text, security severity enums,
# adversarial final gates, and deterministic checks). Also summarizes any
# recorded harness friction reports and dispatch telemetry.
#
# Usage:
#   sdd-audit.sh --kit [--tsv] [--strict]
#   sdd-audit.sh [<project-path>] [--tsv] [--strict]
#   sdd-audit.sh --help
#
# Exit: 0 = clean (or findings without --strict); 1 = findings with --strict; 2 = usage.

set -uo pipefail
export LC_ALL=C

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"

init_colors

usage() { usage_from_header "$0"; exit 0; }

KIT_MODE=0
TSV=0
STRICT=0
TARGET=""

while (( $# )); do
  case "$1" in
    --help|-h) usage ;;
    --kit) KIT_MODE=1 ;;
    --tsv) TSV=1 ;;
    --strict) STRICT=1 ;;
    --)
      shift
      while (( $# )); do
        [[ -z "$TARGET" ]] || { echo "unexpected arg: $1" >&2; exit 2; }
        TARGET="$1"
        shift
      done
      break
      ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *)
      [[ -z "$TARGET" ]] || { echo "unexpected arg: $1" >&2; exit 2; }
      TARGET="$1"
      ;;
  esac
  shift
done

if (( KIT_MODE )) && [[ -n "$TARGET" ]]; then
  echo "--kit and <project-path> are mutually exclusive" >&2
  exit 2
fi

if (( KIT_MODE )); then
  ROOT="$HUB_DIR"
else
  TARGET="${TARGET:-$PWD}"
  [[ -d "$TARGET" ]] || { echo "target directory not found: $TARGET" >&2; exit 2; }
  ROOT="$(cd -- "$TARGET" && pwd -P)" || exit 2
fi

# Collect files to scan (portable bash 3.2 array).
FILES=()
add_file() {
  local f="$1"
  [[ -f "$f" && ! -L "$f" ]] || return 0
  FILES+=("$f")
}

if (( KIT_MODE )); then
  for f in "$ROOT"/skills/*/SKILL.md "$ROOT"/plugin/skills/*/SKILL.md; do
    [[ ! -L "${f%/*}" ]] || continue
    add_file "$f"
    for ref in "${f%/*}"/references/*.md; do add_file "$ref"; done
  done
  for f in "$ROOT"/agents/*.md; do
    add_file "$f"
  done
  while IFS= read -r f; do add_file "$f"; done \
    < <(find "$ROOT/templates" -type f -name '*.md' 2>/dev/null | sort)
  add_file "$ROOT/constitution.md"
  add_file "$ROOT/models.example.yml"
  add_file "$ROOT/models.yml"
else
  add_file "$ROOT/CLAUDE.md"
  add_file "$ROOT/AGENTS.md"
  add_file "$ROOT/.specify/constitution.md"
  add_file "$ROOT/.specify/models.yml"
  add_file "$ROOT/.specify/routing.md"
  for dir in "$ROOT/.claude/skills" "$ROOT/.claude/agents" "$ROOT/.agents/skills" "$ROOT/.agents/agents" "$ROOT/skills" "$ROOT/agents"; do
    [[ -d "$dir" && ! -L "$dir" ]] || continue
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      add_file "$f"
    done < <(find "$dir" -maxdepth 3 -type f -name '*.md' 2>/dev/null | LC_ALL=C sort)
  done
fi

tmp_findings="$(mktemp "${TMPDIR:-/tmp}/sdd-audit.XXXXXX")" || exit 2
trap 'rm -f "$tmp_findings"' EXIT

scan_file() { # <abs-path>
  local f="$1" rel bytes
  rel="${f#"$ROOT"/}"

  # 1. Oversized skill check (Antigravity 24,000-byte truncation ceiling).
  case "$f" in
    */SKILL.md)
      bytes="$(wc -c < "$f" | tr -d ' ')"
      if (( bytes > 24000 )); then
        printf 'warn\toversized-skill\t%s\t1\t%s bytes exceeds 24000-byte skill load limit\n' "$rel" "$bytes" >> "$tmp_findings"
      fi
      ;;
  esac

  # 2. Content checks via single-pass BSD/GNU awk.
  local is_yaml=0
  case "$f" in *.yml|*.yaml) is_yaml=1 ;; esac

  SA_REL="$rel" SA_YAML="$is_yaml" awk '
    function strip_code_spans(s,   out, i, n, k, j, run, found) {
      out = ""
      i = 1
      n = length(s)
      while (i <= n) {
        if (substr(s, i, 1) != "`") {
          out = out substr(s, i, 1)
          i++
          continue
        }
        k = 0
        while (i + k <= n && substr(s, i + k, 1) == "`") k++
        j = i + k
        found = 0
        while (j <= n) {
          if (substr(s, j, 1) == "`") {
            run = 0
            while (j + run <= n && substr(s, j + run, 1) == "`") run++
            if (run == k) { found = j + run; break }
            j += run
          } else {
            j++
          }
        }
        if (found > 0) i = found
        else { out = out substr(s, i, k); i += k }
      }
      return out
    }
    function clean_prose(line,   s, out, i, n, ch, prev_c, next_c) {
      # Strip CommonMark inline code spans (any exact backtick-run length) so
      # pattern references in docs/skills do not self-trigger.
      s = strip_code_spans(line)
      # Strip Markdown emphasis markers so bold/italic does not split matched phrases.
      gsub(/\*\*/, "", s)
      gsub(/__/, "", s)
      gsub(/\*/, "", s)
      # Strip single-underscore emphasis markers without breaking snake_case identifiers.
      out = ""
      n = length(s)
      for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (ch == "_") {
          prev_c = (i > 1) ? substr(s, i - 1, 1) : ""
          next_c = (i < n) ? substr(s, i + 1, 1) : ""
          if (!(prev_c ~ /[A-Za-z0-9]/ && next_c ~ /[A-Za-z0-9]/)) continue
        }
        out = out ch
      }
      return out
    }
    function strip_enums(line,   s) {
      s = line
      gsub(/\[CRITICAL\]|CRITICAL\/HIGH|CRITICAL or HIGH|HIGH\/CRITICAL|CRITICAL \| HIGH/, "", s)
      gsub(/CLEARED|READY|SOUND|UNSOUND|BLOCKED|NEEDS WORK|EXTERNAL|NEEDS CLARIFICATION|PASS|FAIL|MISSING|UNKNOWN/, "", s)
      return s
    }
    function trim_ev(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      gsub(/\t/, " ", s)
      if (length(s) > 120) s = substr(s, 1, 117) "..."
      return s
    }
    function is_gate_isolation(txt) {
      return (txt ~ /(^|[^a-z])(opponent|reality[- ]check|security[- ]reviewer|either gate|two gates|adversarial gates?|run a gate|self-run gates?|never self-run|gate self-execution|review gate)([^a-z]|$)/)
    }
    function match_rs(txt) {
      return (txt ~ /<(scratchpad|brainstorm|thinking)>/ || txt ~ /think step[- ]by[- ]step/ || txt ~ /(^|[^a-z])think harder([^a-z]|$)/ || txt ~ /(^|[^a-z])think (very |really )?hard([.,;:!]|$| (about|before|and|on|through|to)([^a-z]|$))/ || txt ~ /don.?t overthink|do not overthink/ || txt ~ /(show|write out)( all of)? your reasoning/)
    }
    function match_vr(txt) {
      return (txt ~ /double[- ]check your work/ || txt ~ /re-verify before responding/ || txt ~ /verify twice/ || txt ~ /re-read each file after editing/ || txt ~ /re-read the exact ([a-z]+ )?lines? before (you )?(act|edit|chang|respond|answer)/)
    }
    function match_del(txt) {
      if (is_gate_isolation(txt)) return 0
      return (txt ~ /never write code yourself/ || txt ~ /you do not write code yourself/ || txt ~ /never implement\./ || txt ~ /always delegate/ || txt ~ /don.?t bypass them even if you/ || txt ~ /orchestrator never writes/ || txt ~ /the routed expert edits, you do not/)
    }
    function match_bp(txt) {
      return (txt ~ /no .?great, let me proceed/ || txt ~ /(never|don.?t) start with .?certainly/)
    }
    function reset_window() {
      prev_pl = ""; prev_line = 0; prev_raw = ""
      prev_hit_rs = 0; prev_hit_vr = 0; prev_hit_del = 0; prev_hit_bp = 0
    }
    function report(sev, pat, lno, ev) {
      printf "%s\t%s\t%s\t%d\t%s\n", sev, pat, rel, lno, trim_ev(ev)
    }
    BEGIN {
      rel = ENVIRON["SA_REL"]
      is_yaml = ENVIRON["SA_YAML"] + 0
      in_fm = 0
      fence_char = ""
      fence_len = 0
      caps_count = 0
      caps_first_line = 0
      caps_first_ev = ""
      reset_window()
    }
    {
      raw = $0
      sub(/\r$/, "", raw)
      if (!is_yaml) {
        if (NR == 1 && raw ~ /^---[[:space:]]*$/) { in_fm = 1; next }
        if (in_fm) {
          if (raw ~ /^---[[:space:]]*$/) in_fm = 0
          next
        }
        if (fence_char != "") {
          if (fence_char == "`" && raw ~ /^[ \t]*```+[[:space:]]*$/) {
            fm = raw; sub(/^[ \t]+/, "", fm); sub(/[[:space:]]+$/, "", fm)
            if (length(fm) >= fence_len) { fence_char = ""; fence_len = 0 }
          } else if (fence_char == "~" && raw ~ /^[ \t]*~~~+[[:space:]]*$/) {
            fm = raw; sub(/^[ \t]+/, "", fm); sub(/[[:space:]]+$/, "", fm)
            if (length(fm) >= fence_len) { fence_char = ""; fence_len = 0 }
          }
          next
        }
        if (match(raw, /^[ \t]*```+/)) {
          fm = substr(raw, 1, RLENGTH); sub(/^[ \t]+/, "", fm)
          finfo = substr(raw, RLENGTH + 1)
          # CommonMark: backtick fence info strings cannot contain backticks
          # (so single-line ```bash``` ... is an inline code span, not a fence).
          if (index(finfo, "`") == 0) {
            fence_char = "`"; fence_len = length(fm); reset_window(); next
          }
        } else if (match(raw, /^[ \t]*~~~+/)) {
          fm = substr(raw, 1, RLENGTH); sub(/^[ \t]+/, "", fm)
          fence_char = "~"; fence_len = length(fm); reset_window(); next
        }
      }

      if (is_yaml) {
        low = tolower(raw)
      } else {
        prose = clean_prose(raw)
        low = tolower(prose)
      }

      # Retired model fossils apply to both YAML policies and markdown prose
      # (inline backticks in markdown are already stripped by clean_prose).
      if (low ~ /(^|[^a-z0-9_-])(claude-2([.-][0-9]+)?|claude-3([.-][0-9]+)*(-[a-z0-9]+([.-][a-z0-9]+)*)?|claude-instant(-[0-9]+(\.[0-9]+)*)?|claude-(opus|sonnet)-4[.-]0(-[0-9]+)?|claude-(opus|sonnet)-4-20[0-9]+|claude-opus-4[.-]1(-[0-9]+)?|claude-sonnet-4[.-]5(-[0-9]+)?|gpt-4o(-[a-z0-9]+([.-][a-z0-9]+)*)?|gpt-4-turbo(-[a-z0-9]+([.-][a-z0-9]+)*)?|o1-preview(-[0-9]+(-[0-9]+)*)?)([^a-z0-9_.-]|\.[^a-z0-9]|\.$|$)/) {
        # Skip comments in YAML that explicitly document retirement.
        if (!(is_yaml && raw ~ /^[[:space:]]*#/ && low ~ /retire|old|legacy/)) {
          report("warn", "retired-model-fossil", NR, raw)
        }
      }
      if (is_yaml) next

      pl = low
      gsub(/[[:space:]]+/, " ", pl)
      sub(/^ /, "", pl); sub(/ $/, "", pl)

      if (pl == "" || raw ~ /^#+[[:space:]]/) {
        reset_window()
      }

      pair_pl = (prev_pl != "" && pl != "") ? (prev_pl " " pl) : ""

      # Reasoning scaffolds
      hit_rs = 0
      if (match_rs(pl)) {
        report("warn", "reasoning-scaffold", NR, raw); hit_rs = 1
      } else if (pair_pl != "" && !prev_hit_rs && match_rs(pair_pl)) {
        report("warn", "reasoning-scaffold", prev_line, prev_raw " " raw); hit_rs = 1
      }

      # Generic checkless verification rituals
      hit_vr = 0
      if (match_vr(pl)) {
        report("warn", "verification-ritual", NR, raw); hit_vr = 1
      } else if (pair_pl != "" && !prev_hit_vr && match_vr(pair_pl)) {
        report("warn", "verification-ritual", prev_line, prev_raw " " raw); hit_vr = 1
      }

      # Standing non-gate delegation mandates (never flag gate isolation)
      hit_del = 0
      if (match_del(pl)) {
        report("warn", "delegation-mandate", NR, raw); hit_del = 1
      } else if (pair_pl != "" && !prev_hit_del && match_del(pair_pl)) {
        report("warn", "delegation-mandate", prev_line, prev_raw " " raw); hit_del = 1
      }

      # Output-style banned phrase tic lists
      hit_bp = 0
      if (match_bp(pl)) {
        report("warn", "banned-phrase-style", NR, raw); hit_bp = 1
      } else if (pair_pl != "" && !prev_hit_bp && match_bp(pair_pl)) {
        report("warn", "banned-phrase-style", prev_line, prev_raw " " raw); hit_bp = 1
      }

      # Explicit prose boosters
      if (pl ~ /(^|[^a-z])(be|stay) (extra|very|especially|extremely) (careful|cautious)/ ||
          pl ~ /(^|[^a-z0-9 ] *|(please|always|and) )be thorough([^a-z]|$)|be thorough[.!;:]/ ||
          pl ~ /do not be lazy|don.?t be lazy/ ||
          prose ~ /!!/) {
        report("warn", "booster-caps", NR, raw)
      }

      # Count ALL-CAPS boosters in body prose (excluding known enum tokens)
      no_enum = strip_enums(prose)
      tmp = no_enum
      while (match(tmp, /(^|[^A-Za-z0-9_-])(CRITICAL|IMPORTANT|MUST|NEVER|ALWAYS)([^A-Za-z0-9_-]|$)/)) {
        caps_count++
        if (caps_first_line == 0) {
          caps_first_line = NR
          caps_first_ev = raw
        }
        tmp = substr(tmp, RSTART + RLENGTH)
      }

      if (pl != "" && raw !~ /^#+[[:space:]]/) {
        prev_pl = pl; prev_line = NR; prev_raw = raw
        prev_hit_rs = hit_rs; prev_hit_vr = hit_vr; prev_hit_del = hit_del; prev_hit_bp = hit_bp
      }
    }
    END {
      if (caps_count >= 3) {
        report("warn", "booster-caps", caps_first_line, sprintf("(%d ALL-CAPS boosters in body) %s", caps_count, caps_first_ev))
      }
    }
  ' "$f" >> "$tmp_findings" || { echo "sdd-audit.sh: awk failed on $rel" >&2; exit 2; }
}

for f in ${FILES[@]+"${FILES[@]}"}; do
  scan_file "$f"
done

findings_count="$(wc -l < "$tmp_findings" | tr -d ' ')"

# Empirical evidence summary: harness-reports.jsonl & telemetry.jsonl
# Skipped in --tsv mode (which emits only anti-pattern findings).
report_distinct=0
report_total=0
telem_runs=0
telem_fail=0
telem_elapsed=0

if (( ! TSV )); then
  SPEC_ROOTS=()
  [[ -d "$ROOT/.specify/specs" ]] && SPEC_ROOTS+=("$ROOT/.specify/specs")
  (( KIT_MODE )) && [[ -d "$ROOT/specs" ]] && SPEC_ROOTS+=("$ROOT/specs")

  seen_telem_dirs=$'\n'
  seen_report_dirs=$'\n'

  agg_telemetry() { # <phys-spec-dir>
    local dir="$1" tf t_stats r fl el
    case "$seen_telem_dirs" in
      *$'\n'"$dir"$'\n'*) return 0 ;;
    esac
    seen_telem_dirs="${seen_telem_dirs}${dir}"$'\n'
    tf="$dir/notes/verification/telemetry.jsonl"
    [[ -f "$tf" ]] || return 0
    t_stats="$(awk '
      function get_int(line, key,   pat, rest, i) {
        pat = "\"" key "\":"
        i = index(line, pat)
        if (i == 0) return 0
        rest = substr(line, i + length(pat))
        if (match(rest, /^-?[0-9]+/)) return substr(rest, 1, RLENGTH) + 0
        return 0
      }
      /"exit":-?[0-9]+/ {
        runs++
        if (get_int($0, "exit") != 0) fails++
        el_val = get_int($0, "elapsed_s")
        if (el_val > 0) el += el_val
      }
      END { printf "%d\t%d\t%d\n", runs + 0, fails + 0, el + 0 }
    ' "$tf")"
    IFS=$'\t' read -r r fl el <<< "$t_stats"
    telem_runs=$((telem_runs + ${r:-0}))
    telem_fail=$((telem_fail + ${fl:-0}))
    telem_elapsed=$((telem_elapsed + ${el:-0}))
  }

  agg_reports() { # <phys-spec-dir>
    local dir="$1" hf rc_line d t
    case "$seen_report_dirs" in
      *$'\n'"$dir"$'\n'*) return 0 ;;
    esac
    seen_report_dirs="${seen_report_dirs}${dir}"$'\n'
    hf="$dir/notes/verification/harness-reports.jsonl"
    if [[ -f "$hf" && -x "$HUB_DIR/scripts/spec-report.sh" ]]; then
      rc_line="$("$HUB_DIR/scripts/spec-report.sh" count "$dir" 2>/dev/null || true)"
      d="$(printf '%s' "$rc_line" | sed -n 's/^distinct=\([0-9]*\).*/\1/p')"
      t="$(printf '%s' "$rc_line" | sed -n 's/.*total=\([0-9]*\).*/\1/p')"
      report_distinct=$((report_distinct + ${d:-0}))
      report_total=$((report_total + ${t:-0}))
    fi
  }

  for sr in ${SPEC_ROOTS[@]+"${SPEC_ROOTS[@]}"}; do
    for sd in "$sr"/*/; do
      [[ -d "$sd" ]] || continue
      base_sd="$(cd -- "${sd%/}" 2>/dev/null && pwd -P)" || continue
      wt_sd=""
      wt="$(fm_get "$base_sd/STATUS.md" worktree 2>/dev/null || true)"
      if [[ -n "$wt" && "$wt" != "none" ]]; then
        cand_wt="$wt/.specify/specs/$(basename "$base_sd")"
        if [[ -d "$cand_wt" ]]; then
          wt_sd="$(cd -- "$cand_wt" 2>/dev/null && pwd -P)" || wt_sd=""
          [[ "$wt_sd" == "$base_sd" ]] && wt_sd=""
        fi
      fi

      # Gitignored telemetry.jsonl is not copied into worktrees: sum BOTH base
      # (pre-worktree plan/tasks) and worktree (implement) when distinct.
      agg_telemetry "$base_sd"
      [[ -n "$wt_sd" ]] && agg_telemetry "$wt_sd"

      # Git-tracked harness-reports.jsonl: prefer non-empty worktree copy when present
      # (avoiding double-counting committed reports), else fall back to base.
      if [[ -n "$wt_sd" && -s "$wt_sd/notes/verification/harness-reports.jsonl" ]]; then
        agg_reports "$wt_sd"
      else
        agg_reports "$base_sd"
      fi
    done
  done
fi

if (( TSV )); then
  cat "$tmp_findings"
else
  if (( KIT_MODE )); then
    echo "SDD Harness Audit (kit: $ROOT)"
  else
    echo "SDD Harness Audit (project: $ROOT)"
  fi
  echo "Scanned: ${#FILES[@]} file(s)"
  echo
  if (( findings_count == 0 )); then
    echo "  ${GREEN}✓${RESET} 0 harness anti-pattern findings"
  else
    while IFS=$'\t' read -r _ pat rel lno ev; do
      printf '  %s!%s [%s] %s:%s — %s\n' "$YELLOW" "$RESET" "$pat" "$rel" "$lno" "$ev"
    done < "$tmp_findings"
    echo
    echo "Findings: ${YELLOW}$findings_count${RESET}"
  fi
  echo
  echo "Empirical signals:"
  echo "  ${DIM}·${RESET} harness friction reports: distinct=$report_distinct total=$report_total"
  echo "  ${DIM}·${RESET} dispatch telemetry: runs=$telem_runs non-zero=$telem_fail total-elapsed=${telem_elapsed}s"
fi

if (( STRICT && findings_count > 0 )); then
  exit 1
fi
exit 0
