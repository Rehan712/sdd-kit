#!/usr/bin/env bash
# spec-report.sh — record environment, tool, or harness friction during unattended runs.
#
# Name what is broken; never include secret values or raw file contents.
#
# Reports land in <spec-dir>/notes/verification/harness-reports.jsonl (inside
# notes/verification/, so they are excluded from verification fingerprints and
# never stale an active capture or floor). Identical (kind, summary) reports
# are deduplicated by incrementing `count` and updating `last_seen`.
#
# Usage:
#   spec-report.sh add <spec-dir> --kind <env|tool|task|harness|credential|flaky> \
#     --summary "<text>" [--detail "<text>"] [--task T###]
#   spec-report.sh list <spec-dir> [--tsv]
#   spec-report.sh count <spec-dir>
#   spec-report.sh --help
#
# Exit: 0 = ok; 2 = usage/invalid arguments; 3 = secret pattern refused or write error.

set -uo pipefail
export LC_ALL=C

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"
. "$HUB_DIR/scripts/verification-lib.sh"

usage() { usage_from_header "$0"; exit 0; }

[[ "${1:-}" == "--help" || "${1:-}" == "-h" ]] && usage
(( $# >= 2 )) || { usage_from_header "$0" >&2; exit 2; }

CMD="$1"
SPEC_ARG="$2"
shift 2

case "$CMD" in
  add|list|count) ;;
  *) echo "unknown subcommand '$CMD' (expected: add, list, count)" >&2; exit 2 ;;
esac

[[ -d "$SPEC_ARG" ]] || { echo "spec directory not found: $SPEC_ARG" >&2; exit 2; }
SPEC_DIR="$(cd -- "$SPEC_ARG" && pwd -P)" || exit 3
REPORT_FILE="$SPEC_DIR/notes/verification/harness-reports.jsonl"

check_no_secrets() { # <text>
  local text="$1"
  [[ -n "$text" ]] || return 0
  # Stage 1: high-confidence known secret token formats and PEM headers.
  if printf '%s\n' "$text" | grep -qE -e \
    '(^|[^A-Za-z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)|(^|[^A-Za-z0-9_])sk[-_](live|test|ant|proj)[-_][A-Za-z0-9_-]{12,}|(^|[^A-Za-z0-9_])(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})|(^|[^A-Za-z0-9_])xox[baprs]-[A-Za-z0-9-]{10,}|(^|[^A-Za-z0-9_])AIza[0-9A-Za-z_-]{35}|(^|[^A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}'; then
    echo "spec-report.sh: refused — input matches a secret/credential pattern. Redact secret values and raw file contents, then retry." >&2
    return 3
  fi
  if printf '%s\n' "$text" | grep -qiE -e '-----BEGIN [A-Z ]*PRIVATE KEY-----'; then
    echo "spec-report.sh: refused — input matches a secret/credential pattern. Redact secret values and raw file contents, then retry." >&2
    return 3
  fi
  # Stage 2: context-aware scan for Bearer tokens, credentialed URLs, and
  # generic secret/password/token/api_key assignments (including JSON-quoted).
  if ! printf '%s\n' "$text" | awk '
    function is_placeholder(v,   lv) {
      lv = tolower(v)
      if (lv ~ /^\[?redacted\]?$/) return 1
      if (lv ~ /^<[^>[:space:]]+>$/) return 1
      if (lv ~ /^\*\*\*+$/ || lv ~ /^\.\.\.+$/ || lv ~ /^xxxx+$/) return 1
      if (lv ~ /^(unset|missing|undefined|null|none|empty|placeholder|example|changeme|dummy|fake|invalid|expired|revoked|required|needed|rotated|rejected|your[_-][a-z0-9_-]+)$/) return 1
      return 0
    }
    function is_env_name(v) {
      return (v ~ /^\$?[A-Z][A-Z0-9]*_[A-Z0-9_]+$/ || v ~ /^\$\{[A-Z][A-Z0-9]*_[A-Z0-9_]+\}$/)
    }
    function scan_line(line,   low, s, ls, m, sep, quoted, val, fc, i, n, ch, ci, pw) {
      low = tolower(line)

      # 2a. Bearer tokens (unquoted or quoted)
      s = line; ls = low
      while (match(ls, /(^|[^a-z0-9_])bearer[[:space:]]+/)) {
        s = substr(s, RSTART + RLENGTH)
        ls = substr(ls, RSTART + RLENGTH)
        fc = substr(s, 1, 1)
        val = ""
        if (fc == "\"" || fc == "\047") {
          n = length(s)
          for (i = 2; i <= n; i++) {
            ch = substr(s, i, 1)
            if (ch == "\\" && i < n) {
              val = val ch substr(s, i + 1, 1)
              i++
            } else if (ch == fc) {
              break
            } else {
              val = val ch
            }
          }
        } else if (match(s, /^[^][:space:],;"\047`)]+/)) {
          val = substr(s, 1, RLENGTH)
        }
        if (length(val) >= 16 && !is_placeholder(val) && !is_env_name(val)) exit 1
      }

      # 2b. Credentialed URLs (scheme://user:pass@host)
      s = line
      while (match(s, /[A-Za-z][A-Za-z0-9+.-]*:\/\/[^[:space:]:\/@]+:[^[:space:]@]+@/)) {
        m = substr(s, RSTART, RLENGTH)
        s = substr(s, RSTART + RLENGTH)
        sub(/^[^:]+:\/\//, "", m)
        sub(/@$/, "", m)
        ci = index(m, ":")
        pw = substr(m, ci + 1)
        if (length(pw) >= 6 && !is_placeholder(pw) && !is_env_name(pw)) exit 1
      }

      # 2c. Generic secret/password/token/api_key assignments (prefixed, camelCase, JSON)
      s = line; ls = low
      while (match(ls, /(^|[^a-z0-9_-])["\047`]?[a-z0-9_-]*(password|passwd|api[_-]?key|client[_-]?secret|access[_-]?key|secret([_-]?key)?|token)["\047`]?[[:space:]]*[:=][[:space:]]*/)) {
        m = substr(ls, RSTART, RLENGTH)
        sub(/[[:space:]]+$/, "", m)
        sep = substr(m, length(m), 1)
        s = substr(s, RSTART + RLENGTH)
        ls = substr(ls, RSTART + RLENGTH)
        quoted = 0
        val = ""
        fc = substr(s, 1, 1)
        if (fc == "\"" || fc == "\047") {
          quoted = 1
          n = length(s)
          for (i = 2; i <= n; i++) {
            ch = substr(s, i, 1)
            if (ch == "\\" && i < n) {
              val = val ch substr(s, i + 1, 1)
              i++
            } else if (ch == fc) {
              break
            } else {
              val = val ch
            }
          }
        } else if (substr(s, 1, 2) == "${" && match(s, /^\$\{[^[:space:]}]+\}/)) {
          val = substr(s, 1, RLENGTH)
        } else if (match(s, /^[^[:space:],};"\047`)]+/)) {
          val = substr(s, 1, RLENGTH)
          if (substr(val, 1, 1) != "[") sub(/[].,;)]+$/, "", val)
          else sub(/[.,;)]+$/, "", val)
        }
        if (length(val) >= 8) {
          if (is_placeholder(val) || is_env_name(val)) continue
          if (!quoted && sep == ":" && val ~ /^[A-Za-z][a-z]+$/) continue
          exit 1
        }
      }
    }
    {
      scan_line($0)
      all = (all == "" ? $0 : all " " $0)
    }
    END {
      if (NR > 1) scan_line(all)
    }
  '; then
    echo "spec-report.sh: refused — input matches a secret/credential pattern. Redact secret values and raw file contents, then retry." >&2
    return 3
  fi
  return 0
}

# Parse JSONL lines to TSV (id\tkind\tcount\ttask\tfirst_seen\tlast_seen\tsummary\tdetail)
# Pure BSD/GNU awk, no external JSON parser required.
jsonl_to_tsv() { # <file>
  awk '
    BEGIN {
      for (i = 0; i <= 9; i++) hex[sprintf("%d", i)] = i
      hex["a"] = hex["A"] = 10; hex["b"] = hex["B"] = 11; hex["c"] = hex["C"] = 12
      hex["d"] = hex["D"] = 13; hex["e"] = hex["E"] = 14; hex["f"] = hex["F"] = 15
    }
    function unescape(s,   out, i, c, n, nxt, h1, h2, h3, h4, code) {
      out = ""
      n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i < n) {
          i++
          nxt = substr(s, i, 1)
          if (nxt == "n") out = out " "
          else if (nxt == "r") out = out ""
          else if (nxt == "t") out = out " "
          else if (nxt == "b") out = out ""
          else if (nxt == "f") out = out " "
          else if (nxt == "\"") out = out "\""
          else if (nxt == "\\") out = out "\\"
          else if (nxt == "u" && i + 4 <= n) {
            h1 = substr(s, i + 1, 1); h2 = substr(s, i + 2, 1)
            h3 = substr(s, i + 3, 1); h4 = substr(s, i + 4, 1)
            if ((h1 in hex) && (h2 in hex) && (h3 in hex) && (h4 in hex)) {
              code = ((hex[h1] * 16 + hex[h2]) * 16 + hex[h3]) * 16 + hex[h4]
              if (code == 9 || code == 10 || code == 12) out = out " "
              else if (code >= 32 && code <= 127) out = out sprintf("%c", code)
              i += 4
            } else {
              out = out nxt
            }
          }
          else out = out nxt
        } else {
          out = out c
        }
      }
      return out
    }
    function get_str(line, key,   pat, rest, out, i, c, n) {
      pat = "\"" key "\":\""
      i = index(line, pat)
      if (i == 0) return ""
      rest = substr(line, i + length(pat))
      out = ""
      n = length(rest)
      for (i = 1; i <= n; i++) {
        c = substr(rest, i, 1)
        if (c == "\\" && i < n) {
          out = out c substr(rest, i + 1, 1)
          i++
        } else if (c == "\"") {
          break
        } else {
          out = out c
        }
      }
      return unescape(out)
    }
    function get_num(line, key,   pat, rest) {
      pat = "\"" key "\":"
      i = index(line, pat)
      if (i == 0) return 0
      rest = substr(line, i + length(pat))
      sub(/[^0-9].*$/, "", rest)
      return rest + 0
    }
    NF > 0 {
      id = get_str($0, "id")
      if (id == "") next
      printf "%s\t%s\t%d\t%s\t%s\t%s\t%s\t%s\n", \
        id, \
        get_str($0, "kind"), \
        get_num($0, "count"), \
        get_str($0, "task"), \
        get_str($0, "first_seen"), \
        get_str($0, "last_seen"), \
        get_str($0, "summary"), \
        get_str($0, "detail")
    }
  ' "$1"
}

if [[ "$CMD" == "count" ]]; then
  while (( $# )); do
    case "$1" in
      --help|-h) usage ;;
      *) echo "unexpected args for count: $1" >&2; exit 2 ;;
    esac
    shift
  done
  if [[ ! -f "$REPORT_FILE" ]]; then
    printf 'distinct=0 total=0\n'
    exit 0
  fi
  jsonl_to_tsv "$REPORT_FILE" | awk -F'\t' '
    $1 != "" && NF >= 3 { d++; t += $3 }
    END { printf "distinct=%d total=%d\n", d + 0, t + 0 }
  '
  exit 0
fi

if [[ "$CMD" == "list" ]]; then
  TSV=0
  while (( $# )); do
    case "$1" in
      --tsv) TSV=1 ;;
      --help|-h) usage ;;
      *) echo "unknown flag for list: $1" >&2; exit 2 ;;
    esac
    shift
  done
  [[ -f "$REPORT_FILE" ]] || exit 0
  if (( TSV )); then
    jsonl_to_tsv "$REPORT_FILE"
  else
    jsonl_to_tsv "$REPORT_FILE" | awk -F'\t' '
      $1 != "" {
        meta = "x" $3 ", " $2
        if ($4 != "") meta = meta ", " $4
        if ($8 != "") printf "[%s] (%s) %s — %s\n", $1, meta, $7, $8
        else printf "[%s] (%s) %s\n", $1, meta, $7
      }
    '
  fi
  exit 0
fi

# --- add ----------------------------------------------------------------------
KIND=""
SUMMARY=""
DETAIL=""
TASK=""

while (( $# )); do
  case "$1" in
    --kind)
      shift
      (( $# )) || { echo "--kind requires a value" >&2; exit 2; }
      KIND="$1"
      ;;
    --summary)
      shift
      (( $# )) || { echo "--summary requires a value" >&2; exit 2; }
      SUMMARY="$1"
      ;;
    --detail)
      shift
      (( $# )) || { echo "--detail requires a value" >&2; exit 2; }
      DETAIL="$1"
      ;;
    --task)
      shift
      (( $# )) || { echo "--task requires a value" >&2; exit 2; }
      TASK="$1"
      ;;
    --help|-h) usage ;;
    *) echo "unknown flag for add: $1" >&2; exit 2 ;;
  esac
  shift
done

case "$KIND" in
  env|tool|task|harness|credential|flaky) ;;
  *) echo "invalid or missing --kind '${KIND}' (expected: env|tool|task|harness|credential|flaky)" >&2; exit 2 ;;
esac
[[ -n "$SUMMARY" ]] || { echo "--summary is required" >&2; exit 2; }
if [[ -n "$TASK" && ! "$TASK" =~ ^T[0-9]{3}[a-z0-9]*$ ]]; then
  echo "invalid --task '$TASK' (expected T###[...])" >&2
  exit 2
fi

# Normalize summary whitespace before secret scanning so newline-split secrets
# cannot reassemble after check_no_secrets.
NORM_SUMMARY="$(printf '%s' "$SUMMARY" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//')"
[[ -n "$NORM_SUMMARY" ]] || { echo "--summary cannot be blank" >&2; exit 2; }

check_no_secrets "$SUMMARY" || exit 3
check_no_secrets "$NORM_SUMMARY" || exit 3
check_no_secrets "$DETAIL" || exit 3

NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# shellcheck disable=SC2034  # consumed by vf_fast_unlock in verification-lib.sh
VF_FAST_LOCK_PATH=''
# shellcheck disable=SC2034  # consumed by vf_fast_unlock in verification-lib.sh
VF_FAST_LOCK_TOKEN=''
tmp_out=''
res_meta=''
cleanup() {
  rm -f "${tmp_out:-}" "${res_meta:-}"
  vf_fast_unlock
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

vf_fast_lock "$SPEC_DIR" || exit 3
mkdir -p "$SPEC_DIR/notes/verification" || exit 3

tmp_out="$(mktemp "$SPEC_DIR/notes/verification/.harness-reports.XXXXXX")" || exit 3
res_meta="$(mktemp "$SPEC_DIR/notes/verification/.harness-meta.XXXXXX")" || exit 3

if [[ ! -f "$REPORT_FILE" ]]; then
  : > "$REPORT_FILE" || exit 3
fi

SR_KIND="$KIND" SR_SUMMARY="$NORM_SUMMARY" SR_DETAIL="$DETAIL" SR_TASK="$TASK" SR_NOW="$NOW" SR_META="$res_meta" \
awk '
  function jesc(s,   out, i, c, n) {
    out = ""
    n = length(s)
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (c == "\\") out = out "\\\\"
      else if (c == "\"") out = out "\\\""
      else if (c in ctrl) out = out ctrl[c]
      else out = out c
    }
    return out
  }
  function unescape(s,   out, i, c, n, nxt, h1, h2, h3, h4, code) {
    out = ""
    n = length(s)
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (c == "\\" && i < n) {
        i++
        nxt = substr(s, i, 1)
        if (nxt == "n") out = out "\n"
        else if (nxt == "r") out = out "\r"
        else if (nxt == "t") out = out "\t"
        else if (nxt == "b") out = out "\b"
        else if (nxt == "f") out = out "\f"
        else if (nxt == "\"") out = out "\""
        else if (nxt == "\\") out = out "\\"
        else if (nxt == "u" && i + 4 <= n) {
          h1 = substr(s, i + 1, 1); h2 = substr(s, i + 2, 1)
          h3 = substr(s, i + 3, 1); h4 = substr(s, i + 4, 1)
          if ((h1 in hex) && (h2 in hex) && (h3 in hex) && (h4 in hex)) {
            code = ((hex[h1] * 16 + hex[h2]) * 16 + hex[h3]) * 16 + hex[h4]
            if (code >= 1 && code <= 127) {
              out = out sprintf("%c", code)
              i += 4
            } else {
              out = out "\\" nxt
            }
          } else {
            out = out nxt
          }
        }
        else out = out nxt
      } else {
        out = out c
      }
    }
    return out
  }
  function get_str(line, key,   pat, rest, out, i, c, n) {
    pat = "\"" key "\":\""
    i = index(line, pat)
    if (i == 0) return ""
    rest = substr(line, i + length(pat))
    out = ""
    n = length(rest)
    for (i = 1; i <= n; i++) {
      c = substr(rest, i, 1)
      if (c == "\\" && i < n) {
        out = out c substr(rest, i + 1, 1)
        i++
      } else if (c == "\"") {
        break
      } else {
        out = out c
      }
    }
    return unescape(out)
  }
  function get_num(line, key,   pat, rest, i) {
    pat = "\"" key "\":"
    i = index(line, pat)
    if (i == 0) return 0
    rest = substr(line, i + length(pat))
    sub(/[^0-9].*$/, "", rest)
    return rest + 0
  }
  function emit(id, kind, cnt, task, first, last, summary, detail) {
    printf "{\"id\":\"%s\",\"kind\":\"%s\",\"count\":%d,\"task\":\"%s\",\"first_seen\":\"%s\",\"last_seen\":\"%s\",\"summary\":\"%s\",\"detail\":\"%s\"}\n", \
      jesc(id), jesc(kind), cnt, jesc(task), jesc(first), jesc(last), jesc(summary), jesc(detail)
  }
  BEGIN {
    for (i = 1; i < 32; i++) ctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
    ctrl["\b"] = "\\b"; ctrl["\f"] = "\\f"; ctrl["\n"] = "\\n"; ctrl["\r"] = "\\r"; ctrl["\t"] = "\\t"
    for (i = 0; i <= 9; i++) hex[sprintf("%d", i)] = i
    hex["a"] = hex["A"] = 10; hex["b"] = hex["B"] = 11; hex["c"] = hex["C"] = 12
    hex["d"] = hex["D"] = 13; hex["e"] = hex["E"] = 14; hex["f"] = hex["F"] = 15
    want_kind = ENVIRON["SR_KIND"]
    want_summary = ENVIRON["SR_SUMMARY"]
    want_detail = ENVIRON["SR_DETAIL"]
    want_task = ENVIRON["SR_TASK"]
    now = ENVIRON["SR_NOW"]
    meta_file = ENVIRON["SR_META"]
    matched = 0
    max_id = 0
  }
  NF > 0 {
    id = get_str($0, "id")
    kind = get_str($0, "kind")
    cnt = get_num($0, "count")
    task = get_str($0, "task")
    first = get_str($0, "first_seen")
    last = get_str($0, "last_seen")
    summary = get_str($0, "summary")
    detail = get_str($0, "detail")
    if (id ~ /^HR-[0-9]+$/) {
      num = substr(id, 4) + 0
      if (num > max_id) max_id = num
    }
    if (!matched && kind == want_kind && summary == want_summary) {
      matched = 1
      cnt = cnt + 1
      last = now
      if (want_detail != "" && detail == "") detail = want_detail
      if (want_task != "" && task == "") task = want_task
      emit(id, kind, cnt, task, first, last, summary, detail)
      printf "%s\t%d\n", id, cnt > meta_file
    } else {
      print $0
    }
  }
  END {
    if (!matched) {
      new_id = sprintf("HR-%03d", max_id + 1)
      emit(new_id, want_kind, 1, want_task, now, now, want_summary, want_detail)
      printf "%s\t%d\n", new_id, 1 > meta_file
    }
    close(meta_file)
  }
' "$REPORT_FILE" > "$tmp_out"

rc=$?
if (( rc != 0 )); then
  exit 3
fi

mv "$tmp_out" "$REPORT_FILE" || exit 3
tmp_out=''
IFS=$'\t' read -r rec_id rec_cnt < "$res_meta"
cleanup
trap - EXIT HUP INT TERM

printf 'report recorded (%s, count=%s); nobody will answer during this run — continue if possible or stop cleanly if blocked.\n' \
  "$rec_id" "$rec_cnt"
exit 0
