#!/usr/bin/env bash
# model-policy.sh — query/validate the machine-local model policy (models.yml).
#
# The policy maps SDD roles (plan, tasks, opponent, stack-expert, ...) to named
# tiers, and each tier to a model + reasoning effort per CLI. This script is
# the ONE parser for that file — apply-models.sh, build-adapters.sh, and
# sdd-doctor.sh consume it, and skills may call it at runtime.
#
# An optional `dispatch:` map routes a PHASE to the CLI that should run it
# (cross-provider: e.g. tasks on Codex, implement on Copilot). No dispatch
# map = every phase runs in the CLI you're typing in — single-provider
# setups need none of this. `scripts/spec-dispatch.sh` consumes it.
#
# Usage:
#   model-policy.sh get <role> <cli> <field>    # field: model | effort | tier
#   model-policy.sh get <role> claude alias     # the model's alias family
#                                               # (claude-opus-5-5 -> opus): what the
#                                               # Agent tool's `model` param accepts
#   model-policy.sh tier <tier> <cli> <field>   # field: model | effort |
#                                               #        sandbox | approval (codex)
#   model-policy.sh roles                       # role<TAB>tier lines
#   model-policy.sh tiers                       # tier names
#   model-policy.sh dispatch <role>             # CLI that runs the role, if mapped
#   model-policy.sh dispatch                    # all mappings: role<TAB>cli lines
#   model-policy.sh limit <present|short|long|fallback|backoff_minutes>
#                                               # query optional usage-limit policy
#   model-policy.sh show                        # human table of the policy
#   model-policy.sh check                       # validate; exit 1 on errors
#   model-policy.sh --file <path> <cmd> ...     # use another policy file
#                                               # (--file must PRECEDE the command;
#                                               # edits on a --file target skip the
#                                               # re-stamp, like --no-apply)
#   model-policy.sh --project <dir> <cmd> ...   # overlay that project's
#                                               # .specify/models.yml (below);
#                                               # read commands only
#   model-policy.sh --project <dir> overrides   # the roles the project remaps:
#                                               # role<TAB>tier<TAB>claude alias
#                                               # <TAB>claude effort lines (`-` =
#                                               # unset) — what a dispatcher passes
#                                               # as the Agent tool's model/effort
#
# PROJECT OVERLAY. A project may commit `<project>/.specify/models.yml` holding
# `roles:` and/or `dispatch:` — nothing else. `--project <dir>` (the project
# root, a spec worktree, or any directory inside one) lays those rows over the
# machine policy for that one query. Tiers stay machine-local: the project
# names a tier, each machine's models.yml says what the tier is. A project
# role naming a tier this machine does not define is skipped (the machine's
# mapping stands; `check` warns). Only runtime lookups take `--project` —
# project-routing.sh/spec-dispatch.sh and the Agent tool's `model` param; the stamped copies in
# build/ and the Codex/Copilot/Antigravity adapters are machine-wide and never read it.
#
# Editing (non-interactive; the wizard scripts/configure-models.sh remains the
# interactive path). Every edit is validated BEFORE it is saved — an invalid
# value never lands in models.yml — and then re-stamps the generated skill and
# agent copies plus the Codex/Copilot/Antigravity adapters automatically, so the change is
# live everywhere without a separate apply step:
#   model-policy.sh update <role> <model> [<effort>] [--cli <cli>] [--solo]
#                                               # role-centric shortcut: edits the
#                                               # tier the role points at (default
#                                               # --cli claude); warns about sibling
#                                               # roles sharing that tier. --solo:
#                                               # sharing siblings keep the old tier —
#                                               # the role is split onto its own new
#                                               # tier (named after the role, cloned
#                                               # from the shared one) before the edit
#   model-policy.sh set tier <tier> <cli> <model|effort|sandbox|approval> <value>
#                                               # sandbox/approval are codex-only:
#                                               # sandbox_mode + approval_policy in
#                                               # the tier's profile file — subagents
#                                               # inherit them from the session
#   model-policy.sh set role <role> <tier>      # remap a role to another tier
#   model-policy.sh set dispatch <role> <cli>   # route a phase to another CLI
#   model-policy.sh set on_limit <short|long|fallback|backoff_minutes> <value>
#   model-policy.sh unset tier <tier> <cli> <model|effort|sandbox|approval>
#   model-policy.sh unset tier <tier>           # drop the WHOLE tier (refused while
#                                               # any role still points at it)
#   model-policy.sh unset role <role>           # role falls back to session default
#   model-policy.sh unset dispatch <role>       # phase runs locally again
#   model-policy.sh unset on_limit [<key>]       # remove one key, or the whole block
#   ... --no-apply                              # save only; skip the re-stamp
#
# Edits rewrite models.yml canonically (schema order, standard header) — inline
# comments are not preserved; models.example.yml documents the schema. Running
# Claude sessions load agent models at startup, so they pick up edits on the
# next session.
#
# `get`/`tier`/`dispatch <role>` print the single value and exit 0. An unset
# value prints nothing and exits 1 (callers treat that as "leave the CLI's
# default" / "run locally").
# A missing policy file exits 3 (policy not configured) for every command.

set -euo pipefail

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"
POLICY="$HUB_DIR/models.yml"

init_colors

usage() { usage_from_header "$0"; exit 0; }

CUSTOM_FILE=0
NO_APPLY=0
PROJECT_ARG=""
PROJECT_POLICY=""

while (( $# )); do
  case "$1" in
    --help|-h) usage ;;
    --file) shift; POLICY="${1:?--file needs a path}"; CUSTOM_FILE=1 ;;
    --project) shift; PROJECT_ARG="${1:?--project needs a directory}" ;;
    --no-apply) NO_APPLY=1 ;;
    *) break ;;
  esac
  shift
done

CMD="${1:-}"
[[ -z "$CMD" ]] && usage

# --no-apply may also trail the subcommand args (set/unset/update).
_args=()
for _a in "${@:2}"; do
  [[ "$_a" == "--no-apply" ]] && { NO_APPLY=1; continue; }
  _args+=("$_a")
done
set -- "$CMD" ${_args[@]+"${_args[@]}"}

[[ -f "$POLICY" ]] || { echo "no model policy at $POLICY (run scripts/configure-models.sh)" >&2; exit 3; }

# --project <dir>: the directory's own .specify/models.yml (a project root or
# a spec worktree), else the one at the project root the directory resolves to.
if [[ -n "$PROJECT_ARG" ]]; then
  [[ -d "$PROJECT_ARG" ]] || { echo "--project: not a directory: $PROJECT_ARG" >&2; exit 2; }
  case "$CMD" in
    set|unset|update)
      echo "--project is read-only: '$CMD' edits the machine policy ($POLICY). A project's overrides are edited by hand in <project>/.specify/models.yml" >&2
      exit 2 ;;
  esac
  if [[ -f "$PROJECT_ARG/.specify/models.yml" ]]; then
    PROJECT_POLICY="$PROJECT_ARG/.specify/models.yml"
  else
    _root="$("$HUB_DIR/scripts/project-detect.sh" "$PROJECT_ARG" 2>/dev/null | head -1)" || _root=""
    if [[ -n "$_root" && -f "$_root/.specify/models.yml" ]]; then PROJECT_POLICY="$_root/.specify/models.yml"; fi
  fi
fi

KNOWN_ROLES="specify plan tasks implement implement-hard review retro onboard go audit orchestrator opponent reality-check security-reviewer test-engineer stack-expert explore"

# Flatten a policy file to TSV:
#   tier<TAB><name><TAB><key><TAB><value>
#   role<TAB><name><TAB><tier>
#   dispatch<TAB><role><TAB><cli>
#   limit<TAB>__present<TAB>1
#   limit<TAB><short|long|fallback|backoff_minutes><TAB><value>
flatten_file() {  # <policy file>
  awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*$/ { next }
    /^tiers:/ { sect="tiers"; next }
    /^roles:/ { sect="roles"; next }
    /^dispatch:/ { sect="dispatch"; next }
    /^on_limit:[[:space:]]*$/ { sect="on_limit"; print "limit\t__present\t1"; next }
    /^[^[:space:]]/ { sect=""; next }                # any other top-level key
    {
      line=$0
      sub(/[[:space:]]+#.*$/, "", line)             # inline comments
      # Count tabs as indent too (2 cols each) — a tab-indented models.yml
      # must not silently parse to zero tiers.
      indent=0; ci=1
      while ((c = substr(line, ci, 1)) == " " || c == "\t") { indent += (c=="\t" ? 2 : 1); ci++ }
      sub(/^[[:space:]]+/, "", line)
      eq=index(line, ":")
      if (eq==0) next
      key=substr(line, 1, eq-1)
      val=substr(line, eq+1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      gsub(/^["'\'']|["'\'']$/, "", val)
      if (sect=="tiers") {
        if (indent==2 && val=="") { tier=key; next }
        if (indent>=4 && tier!="" && val!="") printf "tier\t%s\t%s\t%s\n", tier, key, val
      } else if (sect=="roles") {
        if (indent==2 && val!="") printf "role\t%s\t%s\n", key, val
      } else if (sect=="dispatch") {
        if (indent==2 && val!="") printf "dispatch\t%s\t%s\n", key, val
      } else if (sect=="on_limit") {
        if (indent==2) {
          if (key=="fallback") {
            sub(/^\[/, "", val); sub(/\]$/, "", val)
            gsub(/[[:space:]]/, "", val)
            printf "limit\t%s\t%s\n", key, val
          } else if (val!="") {
            printf "limit\t%s\t%s\n", key, val
          }
        }
      }
    }
  ' "$1"
}

# flatten — the effective policy: the machine file, with the project overlay's
# role and dispatch rows replacing the machine's in place (new ones appended).
# A project role whose tier this machine does not define is dropped, so the
# machine's mapping stands instead of the role losing its model altogether.
flatten() {
  if [[ -z "$PROJECT_POLICY" ]]; then flatten_file "$POLICY"; return; fi
  { flatten_file "$POLICY"; printf '%s\n' '--project--'; flatten_file "$PROJECT_POLICY"; } | awk -F'\t' -v OFS='\t' '
    $0=="--project--" { proj=1; next }
    !proj { hub[++n]=$0; if ($1=="tier") tier[$2]=1; next }
    ($1=="role" && ($3 in tier)) || $1=="dispatch" {
      k=$1 SUBSEP $2
      if (!(k in ov)) { ov[k]=$3; kind[++m]=$1; name[m]=$2 }
    }
    END {
      for (i=1; i<=n; i++) {
        split(hub[i], f, "\t"); k=f[1] SUBSEP f[2]
        if ((f[1]=="role" || f[1]=="dispatch") && (k in ov)) { print f[1], f[2], ov[k]; used[k]=1 }
        else print hub[i]
      }
      for (i=1; i<=m; i++) { k=kind[i] SUBSEP name[i]; if (!(k in used)) print kind[i], name[i], ov[k] }
    }'
}

tier_field() {  # <tier> <key>
  flatten | awk -F'\t' -v t="$1" -v k="$2" '$1=="tier" && $2==t && $3==k { print $4; exit }'
}

role_tier() {  # <role>
  flatten | awk -F'\t' -v r="$1" '$1=="role" && $2==r { print $3; exit }'
}

# claude_alias <claude_model> — the alias family the Agent tool's `model` param
# accepts; a full id maps to its family (claude-opus-5-5 -> opus). Prints
# nothing for a value with no family (inherit, an unrecognized id).
claude_alias() {
  local v="$1"
  case "$v" in
    opus|sonnet|haiku|fable) echo "$v" ;;
    claude-opus-*|claude-sonnet-*|claude-haiku-*|claude-fable-*) v="${v#claude-}"; echo "${v%%-*}" ;;
  esac
}

limit_present() {
  [[ "$(flatten | awk -F'\t' '$1=="limit" && $2=="__present" { found=1 } END { print found ? 1 : 0 }')" == "1" ]]
}

limit_field() {  # <short|long|fallback|backoff_minutes>
  flatten | awk -F'\t' -v k="$1" '$1=="limit" && $2==k { print $3; exit }'
}

limit_key_configured() {
  flatten | awk -F'\t' -v k="$1" '$1=="limit" && $2==k { found=1 } END { exit(found ? 0 : 1) }'
}

# --- editing -------------------------------------------------------------------
# Edits go flatten -> mutate the TSV -> emit_policy (canonical rewrite) ->
# validate the candidate with `check` -> atomic mv -> re-stamp. A candidate
# that fails validation never replaces models.yml.

# validate_field <cli> <field> <value> — refuse bad input before any rewrite.
validate_field() {
  local cli="$1" field="$2" val="$3"
  # Control whitespace would corrupt the TSV edit pipeline — refuse for any CLI.
  if [[ "$val" == *$'\t'* || "$val" == *$'\n'* ]]; then
    echo "invalid $cli $field: value must not contain tabs or newlines" >&2
    exit 2
  fi
  case "$field" in
    model)
      if [[ "$cli" == "claude" && ! "$val" =~ ^(opus|sonnet|haiku|fable|inherit|claude-[a-z0-9.-]+)$ ]]; then
        local hint=""
        [[ "$val" =~ ^(opus|sonnet|haiku|fable)[-.0-9]+$ ]] \
          && hint=" — did you mean 'claude-$val' (full id) or '${BASH_REMATCH[1]}' (alias)?"
        echo "invalid claude model '$val' (alias opus|sonnet|haiku|fable, inherit, or a claude-* id)$hint" >&2
        exit 2
      fi
      ;;
    effort)
      local allowed="low|medium|high|xhigh|max"
      [[ "$cli" == "codex" ]] && allowed="none|minimal|low|medium|high|xhigh|ultra|max"
      if [[ ! "$val" =~ ^($allowed)$ ]]; then
        echo "invalid $cli effort '$val' (allowed: ${allowed//|/, })" >&2
        exit 2
      fi
      ;;
    sandbox)
      [[ "$cli" == "codex" ]] || { echo "sandbox is a codex-only field (sandbox_mode in the tier profile)" >&2; exit 2; }
      if [[ ! "$val" =~ ^(read-only|workspace-write|danger-full-access)$ ]]; then
        echo "invalid codex sandbox '$val' (allowed: read-only, workspace-write, danger-full-access)" >&2
        exit 2
      fi
      ;;
    approval)
      [[ "$cli" == "codex" ]] || { echo "approval is a codex-only field (approval_policy in the tier profile)" >&2; exit 2; }
      if [[ ! "$val" =~ ^(untrusted|on-failure|on-request|never)$ ]]; then
        echo "invalid codex approval '$val' (allowed: untrusted, on-failure, on-request, never)" >&2
        exit 2
      fi
      ;;
  esac
}

require_cli()   { [[ "$1" =~ ^(claude|codex|copilot|antigravity)$ ]] || { echo "unknown CLI '$1' (claude|codex|copilot|antigravity)" >&2; exit 2; }; }
require_field() { [[ "$1" =~ ^(model|effort|sandbox|approval)$ ]] || { echo "unknown field '$1' (model|effort|sandbox|approval)" >&2; exit 2; }; }
require_name()  { [[ "$2" =~ ^[A-Za-z0-9_-]+$ ]]         || { echo "invalid $1 name '$2' (letters, digits, '-', '_' only)" >&2; exit 2; }; }

require_limit_key() {
  [[ "$1" =~ ^(short|long|fallback|backoff_minutes)$ ]] \
    || { echo "unknown on_limit key '$1' (short|long|fallback|backoff_minutes)" >&2; exit 2; }
}

normalize_limit_fallback() {
  local value="$1" cli seen="," normalized=""
  local -a clis
  [[ "$value" != *$'\t'* && "$value" != *$'\n'* ]] \
    || { echo "invalid on_limit fallback: value must not contain tabs or newlines" >&2; exit 2; }
  [[ -z "$value" ]] && return 0
  [[ "$value" != ,* && "$value" != *, && "$value" != *,,* ]] \
    || { echo "invalid on_limit fallback '$value' (comma-separated CLIs required)" >&2; exit 2; }
  IFS=, read -r -a clis <<< "$value"
  for cli in "${clis[@]}"; do
    require_cli "$cli"
    case "$seen" in
      *",$cli,"*) echo "duplicate on_limit fallback CLI '$cli'" >&2; exit 2 ;;
    esac
    seen="${seen}${cli},"
    normalized="${normalized:+$normalized,}$cli"
  done
  printf '%s\n' "$normalized"
}

normalize_limit_backoff() {
  local value="$1" normalized
  [[ "$value" =~ ^[0-9]+$ ]] \
    || { echo "invalid on_limit backoff_minutes '$value' (base-10 integer 1..10080)" >&2; exit 2; }
  normalized="$(printf '%s\n' "$value" | sed 's/^0*//')"
  [[ -n "$normalized" ]] || normalized=0
  [[ "$normalized" -ge 1 && "$normalized" -le 10080 ]] \
    || { echo "invalid on_limit backoff_minutes '$value' (base-10 integer 1..10080)" >&2; exit 2; }
  printf '%s\n' "$normalized"
}

validate_limit_value() {
  local key="$1" value="$2"
  case "$key" in
    short|long)
      [[ "$value" =~ ^(park|delegate|fail)$ ]] \
        || { echo "invalid on_limit $key action '$value' (park|delegate|fail)" >&2; exit 2; }
      printf '%s\n' "$value"
      ;;
    fallback) normalize_limit_fallback "$value" ;;
    backoff_minutes) normalize_limit_backoff "$value" ;;
  esac
}

# emit_policy — canonical models.yml from flatten-format TSV on stdin. Tier /
# role / dispatch order is first-seen; per-tier keys in schema order, then any
# custom keys. Inline comments are not preserved (schema: models.example.yml).
emit_policy() {
  awk -F'\t' '
    $1=="tier" {
      if (!($2 in tseen)) { tseen[$2]=1; torder[++tn]=$2 }
      if (!(($2 SUBSEP $3) in kseen)) { kseen[$2 SUBSEP $3]=1; korder[$2]=korder[$2] SUBSEP $3 }
      tval[$2 SUBSEP $3]=$4; next
    }
    $1=="role"     { if (!($2 in rseen)) { rseen[$2]=1; rorder[++rn]=$2 }; rval[$2]=$3; next }
    $1=="dispatch" { if (!($2 in dseen)) { dseen[$2]=1; dorder[++dn]=$2 }; dval[$2]=$3; next }
    $1=="limit"    { if (!($2 in lseen)) { lseen[$2]=1; lorder[++ln]=$2 }; lval[$2]=$3; next }
    END {
      print "# Model policy — MACHINE-LOCAL (gitignored). Written by model-policy.sh."
      print "# Schema + docs: models.example.yml. Query: model-policy.sh show. Change:"
      print "# model-policy.sh update/set/unset (validates first, then re-stamps the"
      print "# generated copies + CLI adapters), or the scripts/configure-models.sh wizard."
      print ""
      print "tiers:"
      nschema=split("claude_model claude_effort codex_model codex_effort codex_sandbox codex_approval copilot_model copilot_effort antigravity_model antigravity_effort", schema, " ")
      for (i=1; i<=tn; i++) {
        t=torder[i]
        print "  " t ":"
        for (s=1; s<=nschema; s++)
          if ((t SUBSEP schema[s]) in tval) print "    " schema[s] ": " tval[t SUBSEP schema[s]]
        nk=split(substr(korder[t], 2), keys, SUBSEP)
        for (k=1; k<=nk; k++) {
          known=0
          for (s=1; s<=nschema; s++) if (keys[k]==schema[s]) known=1
          if (!known) print "    " keys[k] ": " tval[t SUBSEP keys[k]]
        }
      }
      print ""
      print "roles:"
      for (i=1; i<=rn; i++) print "  " rorder[i] ": " rval[rorder[i]]
      if (dn > 0) {
        print ""
        print "dispatch:"
        for (i=1; i<=dn; i++) print "  " dorder[i] ": " dval[dorder[i]]
      }
      if ("__present" in lval) {
        print ""
        print "on_limit:"
        nlimit=split("short long fallback backoff_minutes", limits, " ")
        for (s=1; s<=nlimit; s++) {
          key=limits[s]
          if (key in lval) {
            if (key=="fallback") {
              ncli=split(lval[key], clis, ",")
              if (lval[key]=="") print "  fallback: []"
              else {
                line=""
                for (c=1; c<=ncli; c++) line=line (c==1 ? "" : ", ") clis[c]
                print "  fallback: [" line "]"
              }
            } else print "  " key ": " lval[key]
          }
        }
        for (i=1; i<=ln; i++) {
          key=lorder[i]
          known=(key=="__present" || key=="short" || key=="long" || key=="fallback" || key=="backoff_minutes")
          if (!known) print "  " key ": " lval[key]
        }
      }
    }
  '
}

# write_policy <tsv> <description...> — validate the candidate, install it,
# then re-stamp everything the policy feeds (unless --no-apply / --file).
write_policy() {
  local tsv="$1"; shift
  local tmp
  tmp="$(mktemp "$POLICY.XXXXXX")"
  printf '%s\n' "$tsv" | emit_policy > "$tmp"
  if ! "$HUB_DIR/scripts/model-policy.sh" --file "$tmp" check >/dev/null 2>&1; then
    echo "  ${RED}✗${RESET} refusing to write: the result fails validation —" >&2
    "$HUB_DIR/scripts/model-policy.sh" --file "$tmp" check >&2 || true
    rm -f "$tmp"
    exit 1
  fi
  mv "$tmp" "$POLICY"
  local line
  for line in "$@"; do echo "  ${GREEN}✓${RESET} $line"; done
  if (( CUSTOM_FILE || NO_APPLY )); then
    echo "  ${DIM}· stamped copies not refreshed — run scripts/apply-models.sh + build-adapters.sh when ready${RESET}"
    return 0
  fi
  "$HUB_DIR/scripts/apply-models.sh" >/dev/null
  # A sync problem must not abort after the policy is already saved.
  if ! "$HUB_DIR/scripts/sync.sh" >/dev/null 2>&1; then
    echo "  ${YELLOW}!${RESET} sync.sh reported a problem — run scripts/sync.sh to see it" >&2
  fi
  "$HUB_DIR/scripts/build-adapters.sh" >/dev/null
  echo "  ${GREEN}✓${RESET} stamped copies + CLI adapters refreshed"
  echo "  ${DIM}· running Claude sessions load agent models at startup — new sessions pick this up${RESET}"
}

# tsv_upsert <tsv> <kind> <name> [<key>] <value> — replace-or-append one row.
tsv_upsert() {
  local tsv="$1" kind="$2" name="$3" key="" val
  if [[ $# -eq 5 ]]; then key="$4"; val="$5"; else val="$4"; fi
  printf '%s\n' "$tsv" | awk -F'\t' -v OFS='\t' -v kind="$kind" -v name="$name" -v key="$key" -v val="$val" '
    kind=="tier" && $1=="tier" && $2==name && $3==key { print "tier", name, key, val; done=1; next }
    kind!="tier" && $1==kind  && $2==name             { print kind, name, val;       done=1; next }
    { print }
    END {
      if (!done) {
        if (kind=="tier") print "tier", name, key, val
        else              print kind, name, val
      }
    }'
}

# tsv_delete <tsv> <kind> <name> [<key>] — drop matching rows.
tsv_delete() {
  printf '%s\n' "$1" | awk -F'\t' -v kind="$2" -v name="$3" -v key="${4:-}" '
    $1==kind && $2==name && (key=="" || $3==key) { next }
    { print }'
}

case "$CMD" in
  roles)
    flatten | awk -F'\t' '$1=="role" { print $2 "\t" $3 }'
    ;;

  tiers)
    flatten | awk -F'\t' '$1=="tier" { print $2 }' | awk '!seen[$0]++'
    ;;

  dispatch)
    if [[ -n "${2:-}" ]]; then
      v="$(flatten | awk -F'\t' -v r="$2" '$1=="dispatch" && $2==r { print $3; exit }')"
      [[ -n "$v" ]] || exit 1
      echo "$v"
    else
      flatten | awk -F'\t' '$1=="dispatch" { print $2 "\t" $3 }'
    fi
    ;;

  limit)
    KEY="${2:?limit key required (present|short|long|fallback|backoff_minutes)}"
    case "$KEY" in
      present)
        if limit_present; then echo true; else echo false; fi
        ;;
      short|long|fallback|backoff_minutes)
        limit_present || exit 1
        v="$(limit_field "$KEY")"
        if [[ -z "$v" ]]; then
          case "$KEY" in
            short) echo park ;;
            long) echo delegate ;;
            fallback) echo ;;
            backoff_minutes) echo 60 ;;
          esac
        elif [[ "$KEY" == "backoff_minutes" ]]; then
          normalize_limit_backoff "$v"
        else
          echo "$v"
        fi
        ;;
      *) echo "unknown limit key '$KEY' (present|short|long|fallback|backoff_minutes)" >&2; exit 2 ;;
    esac
    ;;

  tier)
    T="${2:?tier name required}"; CLI="${3:?cli required}"; FIELD="${4:?field required}"
    v="$(tier_field "$T" "${CLI}_${FIELD}")"
    [[ -n "$v" ]] || exit 1
    echo "$v"
    ;;

  get)
    ROLE="${2:?role required}"; CLI="${3:?cli required}"; FIELD="${4:?field required}"
    t="$(role_tier "$ROLE")"
    [[ -n "$t" ]] || exit 1
    if [[ "$FIELD" == "tier" ]]; then echo "$t"; exit 0; fi
    if [[ "$FIELD" == "alias" ]]; then
      [[ "$CLI" == "claude" ]] || { echo "alias is a claude-only field" >&2; exit 2; }
      v="$(claude_alias "$(tier_field "$t" claude_model)")"
      [[ -n "$v" ]] || exit 1
      echo "$v"; exit 0
    fi
    v="$(tier_field "$t" "${CLI}_${FIELD}")"
    [[ -n "$v" ]] || exit 1
    echo "$v"
    ;;

  overrides)
    # The roles the overlay remaps to a tier this machine defines — the ones
    # whose stamped copies no longer say what the project asked for.
    [[ -n "$PROJECT_POLICY" ]] || exit 0
    while IFS=$'\t' read -r kind prole ptier; do
      [[ "$kind" == "role" && "$ptier" == "$(role_tier "$prole")" ]] || continue
      a="$(claude_alias "$(tier_field "$ptier" claude_model)")"; e="$(tier_field "$ptier" claude_effort)"
      printf '%s\t%s\t%s\t%s\n' "$prole" "$ptier" "${a:--}" "${e:--}"
    done < <(flatten_file "$PROJECT_POLICY" | awk -F'\t' '$1=="role" && !seen[$2]++')
    ;;

  show)
    echo "Model policy: $POLICY"
    if [[ -n "$PROJECT_POLICY" ]]; then
      echo "Project overlay: $PROJECT_POLICY"
      echo "  overrides (already applied below): $(flatten_file "$PROJECT_POLICY" | awk -F'\t' -v tiers=" $(flatten | awk -F'\t' '$1=="tier" { print $2 }' | tr '\n' ' ')" '
        $1=="role" || $1=="dispatch" {
          printf "%s%s %s -> %s%s", (n++ ? "; " : ""), $1, $2, $3, ($1=="role" && !index(tiers, " " $3 " ") ? " (skipped: no such tier here)" : "")
        } END { if (!n) printf "none" }')"
    fi
    echo
    printf '%-20s %-16s %-22s %-22s %-22s %-22s\n' "ROLE" "TIER" "CLAUDE" "CODEX" "COPILOT" "ANTIGRAVITY"
    while IFS=$'\t' read -r role tier; do
      cm="$(tier_field "$tier" claude_model)";  ce="$(tier_field "$tier" claude_effort)"
      xm="$(tier_field "$tier" codex_model)";   xe="$(tier_field "$tier" codex_effort)"
      pm="$(tier_field "$tier" copilot_model)"; pe="$(tier_field "$tier" copilot_effort)"
      am="$(tier_field "$tier" antigravity_model)"; ae="$(tier_field "$tier" antigravity_effort)"
      printf '%-20s %-16s %-22s %-22s %-22s %-22s\n' "$role" "$tier" \
        "${cm:--}${ce:+ ($ce)}" "${xm:--}${xe:+ ($xe)}" "${pm:--}${pe:+ ($pe)}" "${am:--}${ae:+ ($ae)}"
    done < <(flatten | awk -F'\t' '$1=="role" { print $2 "\t" $3 }')
    dispatch_rows="$(flatten | awk -F'\t' '$1=="dispatch" { print "  " $2 " -> " $3 }')"
    if [[ -n "$dispatch_rows" ]]; then
      echo
      echo "Dispatch (phase -> CLI that runs it; spec-dispatch.sh):"
      echo "$dispatch_rows"
    fi
    ;;

  check)
    errors=0; warnings=0
    fail() { echo "  ${RED}✗${RESET} $1"; errors=$((errors+1)); }
    warn() { echo "  ${YELLOW}!${RESET} $1"; warnings=$((warnings+1)); }

    tiers="$(flatten | awk -F'\t' '$1=="tier" { print $2 }' | sort -u)"
    roles="$(flatten | awk -F'\t' '$1=="role" { print $2 }')"
    [[ -n "$tiers" ]] || fail "no tiers defined"
    [[ -n "$roles" ]] || fail "no roles defined"

    while IFS=$'\t' read -r _ role tier; do
      [[ -n "$role" ]] || continue
      grep -qx "$tier" <<<"$tiers" || fail "role '$role' points at undefined tier '$tier'"
    done < <(flatten | awk -F'\t' '$1=="role"')

    while IFS=$'\t' read -r _ tier key val; do
      [[ -n "$tier" ]] || continue
      case "$key" in
        claude_effort|copilot_effort|antigravity_effort)
          [[ "$val" =~ ^(low|medium|high|xhigh|max)$ ]] || fail "tier '$tier': $key '$val' not in low|medium|high|xhigh|max" ;;
        codex_effort)
          [[ "$val" =~ ^(none|minimal|low|medium|high|xhigh|ultra|max)$ ]] || fail "tier '$tier': codex_effort '$val' not in none|minimal|low|medium|high|xhigh|ultra|max" ;;
        codex_sandbox)
          [[ "$val" =~ ^(read-only|workspace-write|danger-full-access)$ ]] || fail "tier '$tier': codex_sandbox '$val' not in read-only|workspace-write|danger-full-access" ;;
        codex_approval)
          [[ "$val" =~ ^(untrusted|on-failure|on-request|never)$ ]] || fail "tier '$tier': codex_approval '$val' not in untrusted|on-failure|on-request|never" ;;
        claude_model)
          # Hard error: an invalid value here stamps into every generated agent
          # and Claude Code refuses to spawn them (model-not-found at launch).
          [[ "$val" =~ ^(opus|sonnet|haiku|fable|inherit|claude-[a-z0-9.-]+)$ ]] || fail "tier '$tier': claude_model '$val' is not an alias (opus|sonnet|haiku|fable|inherit) or claude-* id — agents stamped with it fail to spawn" ;;
        codex_model|copilot_model|antigravity_model) ;;
        *) warn "tier '$tier': unknown key '$key' (ignored)" ;;
      esac
    done < <(flatten | awk -F'\t' '$1=="tier"')

    while IFS= read -r tier; do
      [[ -n "$tier" ]] || continue
      am="$(tier_field "$tier" antigravity_model)"
      ae="$(tier_field "$tier" antigravity_effort)"
      if [[ -n "$am" && -n "$ae" ]]; then
        case "$am" in
          *-low|*-medium|*-high|*-xhigh|*-max|gemini-pro-orchestrator*)
            warn "tier '$tier': antigravity_model '$am' already fixes effort — omit antigravity_effort or use the base model slug (agy rejects conflicting --model + --effort)" ;;
        esac
      fi
    done <<<"$tiers"

    for known in $KNOWN_ROLES; do
      grep -qx "$known" <<<"$roles" || warn "role '$known' not mapped — that phase/agent keeps the session default (map it: model-policy.sh set role $known <tier>)"
    done

    # [hard] escalation on Claude hands the model's alias family to the Agent
    # tool's `model` param (`get implement-hard claude alias`); a value with no
    # family silently disables it.
    hard_model="$(tier_field "$(role_tier implement-hard)" claude_model)"
    if [[ -n "$hard_model" && -z "$(claude_alias "$hard_model")" ]]; then
      warn "role 'implement-hard': claude_model '$hard_model' has no alias family (opus|sonnet|haiku|fable) — Claude [hard] escalation cannot pass it to the Agent tool, so those tasks stay on the implementer's own tier"
    fi

    # dispatch: — phase -> CLI routing (optional; consumed by spec-dispatch.sh)
    while IFS=$'\t' read -r _ drole dcli; do
      [[ -n "$drole" ]] || continue
      case "$drole" in
        plan|tasks|implement|retro) ;;
        specify) fail "dispatch: 'specify' is an interview — it runs where the user is, never headless" ;;
        review)  fail "dispatch: 'review' needs interactive judgment (merge decisions) — not dispatchable" ;;
        go)      fail "dispatch: 'go' is the autopilot conductor — dispatch its inner phases (plan/tasks/implement) instead" ;;
        *) fail "dispatch: unknown role '$drole' (dispatchable: plan, tasks, implement, retro)" ;;
      esac
      case "$dcli" in
        claude|codex|copilot|antigravity) ;;
        *) fail "dispatch: role '$drole' -> unknown CLI '$dcli' (claude|codex|copilot|antigravity)" ;;
      esac
      case "$dcli" in
        claude|codex|copilot|antigravity)
          command -v "$(cli_bin "$dcli")" >/dev/null 2>&1 \
            || warn "dispatch: '$drole' -> '$dcli' but the $(cli_bin "$dcli") CLI is not on PATH on this machine" ;;
      esac
    done < <(flatten | awk -F'\t' '$1=="dispatch"')

    # on_limit: — opt-in usage-limit handling policy.
    limit_presence="$(flatten | awk -F'\t' '$1=="limit" && $2=="__present" { count++ } END { print count+0 }')"
    if [[ "$limit_presence" -gt 1 ]]; then
      fail "on_limit: duplicate blocks"
    fi
    if [[ "$limit_presence" -eq 1 ]]; then
      while IFS=$'\t' read -r _ key val; do
        [[ "$key" == "__present" ]] && continue
        case "$key" in
          short|long)
            [[ "$val" =~ ^(park|delegate|fail)$ ]] \
              || fail "on_limit: $key action '$val' is not park|delegate|fail"
            ;;
          fallback)
            if [[ -n "$val" ]]; then
              seen=","; duplicate=""
              IFS=, read -r -a fallback_clis <<< "$val"
              for cli in "${fallback_clis[@]}"; do
                [[ "$cli" =~ ^(claude|codex|copilot|antigravity)$ ]] \
                  || fail "on_limit: fallback CLI '$cli' is not claude|codex|copilot|antigravity"
                case "$seen" in *",$cli,"*) duplicate="$cli" ;; esac
                seen="${seen}${cli},"
              done
              [[ -z "$duplicate" ]] || fail "on_limit: duplicate fallback CLI '$duplicate'"
            fi
            ;;
          backoff_minutes)
            if ! ( normalize_limit_backoff "$val" >/dev/null 2>&1 ); then
              fail "on_limit: invalid backoff_minutes '$val' (base-10 integer 1..10080)"
            fi
            ;;
          *) fail "on_limit: unknown key '$key'" ;;
        esac
      done < <(flatten | awk -F'\t' '$1=="limit"')

      duplicate_keys="$(flatten | awk -F'\t' '$1=="limit" && $2!="__present" { count[$2]++ } END { for (key in count) if (count[key] > 1) print key }')"
      while IFS= read -r key; do
        [[ -z "$key" ]] || fail "on_limit: duplicate key '$key'"
      done <<<"$duplicate_keys"
    fi

    # --project: the overlay may only remap roles and dispatch. Everything
    # above already ran against the merged policy; this is what merging hides.
    if [[ -n "$PROJECT_POLICY" ]]; then
      praw="$(flatten_file "$PROJECT_POLICY")"
      if grep -q '^tier	' <<<"$praw"; then
        fail "project overlay defines tiers: — tiers are machine-local; name an existing tier under roles: and define it in each machine's models.yml ($PROJECT_POLICY)"
      fi
      if grep -q '^limit	' <<<"$praw"; then
        fail "project overlay sets on_limit: — usage-limit handling is machine-local ($PROJECT_POLICY)"
      fi
      if ! grep -Eq '^(role|dispatch)	' <<<"$praw"; then
        warn "project overlay overrides nothing — no roles: or dispatch: rows in $PROJECT_POLICY"
      fi
      while IFS=$'\t' read -r kind prole ptier; do
        [[ "$kind" == "role" ]] || continue
        list_has "$KNOWN_ROLES" "$prole" \
          || warn "project overlay: unknown role '$prole' — nothing looks it up (roles: ${KNOWN_ROLES// /, })"
        grep -qx "$ptier" <<<"$tiers" \
          || warn "project overlay: role '$prole' names tier '$ptier', which this machine does not define — the machine's own mapping for '$prole' is used (define it: model-policy.sh set tier $ptier <cli> model <model>)"
      done <<<"$praw"
    fi

    if (( errors == 0 )); then
      echo "  ${GREEN}✓${RESET} model policy valid${PROJECT_POLICY:+ with project overlay} ($(wc -l <<<"$tiers" | tr -d ' ') tiers, $(wc -l <<<"$roles" | tr -d ' ') roles, $warnings warning(s))"
      exit 0
    fi
    echo "  ${RED}$errors error(s)${RESET}, $warnings warning(s) in $POLICY${PROJECT_POLICY:+ + $PROJECT_POLICY}"
    exit 1
    ;;

  set)
    KIND="${2:?set what? (tier|role|dispatch|on_limit)}"
    TSV="$(flatten)"
    case "$KIND" in
      tier)
        T="${3:?tier name required}"; CLI="${4:?cli required}"; FIELD="${5:?field required (model|effort)}"; VAL="${6:?value required}"
        require_name tier "$T"; require_cli "$CLI"; require_field "$FIELD"; validate_field "$CLI" "$FIELD" "$VAL"
        note=""
        flatten | awk -F'\t' '$1=="tier" { print $2 }' | grep -qx "$T" || note=" (new tier)"
        TSV="$(tsv_upsert "$TSV" tier "$T" "${CLI}_${FIELD}" "$VAL")"
        write_policy "$TSV" "tier '$T'$note: ${CLI}_${FIELD} = $VAL"
        ;;
      role)
        R="${3:?role name required}"; T="${4:?tier name required}"
        require_name role "$R"
        flatten | awk -F'\t' '$1=="tier" { print $2 }' | grep -qx "$T" \
          || { echo "tier '$T' is not defined (tiers: $(flatten | awk -F'\t' '$1=="tier" { print $2 }' | sort -u | paste -sd, -))" >&2; exit 2; }
        TSV="$(tsv_upsert "$TSV" role "$R" "$T")"
        write_policy "$TSV" "role '$R' -> tier '$T'"
        ;;
      dispatch)
        R="${3:?role required}"; CLI="${4:?cli required}"
        case "$R" in
          plan|tasks|implement|retro) ;;
          specify) echo "dispatch: 'specify' is an interview — it runs where the user is, never headless" >&2; exit 2 ;;
          review)  echo "dispatch: 'review' needs interactive judgment (merge decisions) — not dispatchable" >&2; exit 2 ;;
          go)      echo "dispatch: 'go' is the autopilot conductor — dispatch its inner phases (plan/tasks/implement) instead" >&2; exit 2 ;;
          *) echo "dispatch: unknown role '$R' (dispatchable: plan, tasks, implement, retro)" >&2; exit 2 ;;
        esac
        require_cli "$CLI"
        command -v "$(cli_bin "$CLI")" >/dev/null 2>&1 \
          || echo "  ${YELLOW}!${RESET} the $(cli_bin "$CLI") CLI is not on PATH on this machine — dispatch will fail until it is installed" >&2
        TSV="$(tsv_upsert "$TSV" dispatch "$R" "$CLI")"
        write_policy "$TSV" "dispatch: $R -> $CLI"
        ;;
      on_limit)
        KEY="${3:?on_limit key required (short|long|fallback|backoff_minutes)}"; VAL="${4:?value required}"
        require_limit_key "$KEY"
        VAL="$(validate_limit_value "$KEY" "$VAL")"
        TSV="$(tsv_upsert "$TSV" limit __present 1)"
        TSV="$(tsv_upsert "$TSV" limit "$KEY" "$VAL")"
        write_policy "$TSV" "on_limit: $KEY = ${VAL:-[]}"
        ;;
      *) echo "unknown set target '$KIND' (tier|role|dispatch|on_limit)" >&2; exit 2 ;;
    esac
    ;;

  unset)
    KIND="${2:?unset what? (tier|role|dispatch|on_limit)}"
    TSV="$(flatten)"
    case "$KIND" in
      tier)
        T="${3:?tier name required}"
        if [[ -z "${4:-}" ]]; then
          # No <cli> <field> → drop the whole tier.
          flatten | awk -F'\t' '$1=="tier" { print $2 }' | grep -qx "$T" \
            || { echo "nothing to unset: tier '$T' is not defined" >&2; exit 1; }
          pointing="$(flatten | awk -F'\t' -v t="$T" '$1=="role" && $3==t { print $2 }' | paste -sd, -)"
          [[ -z "$pointing" ]] \
            || { echo "tier '$T' is still in use by role(s): $pointing — remap them first (model-policy.sh set role <role> <tier>)" >&2; exit 2; }
          TSV="$(tsv_delete "$TSV" tier "$T")"
          write_policy "$TSV" "tier '$T' removed"
        else
          CLI="${4}"; FIELD="${5:?field required (model|effort)}"
          require_cli "$CLI"; require_field "$FIELD"
          [[ -n "$(tier_field "$T" "${CLI}_${FIELD}")" ]] \
            || { echo "nothing to unset: tier '$T' has no ${CLI}_${FIELD}" >&2; exit 1; }
          TSV="$(tsv_delete "$TSV" tier "$T" "${CLI}_${FIELD}")"
          write_policy "$TSV" "tier '$T': ${CLI}_${FIELD} removed (that CLI keeps its session default)"
        fi
        ;;
      role)
        R="${3:?role name required}"
        [[ -n "$(role_tier "$R")" ]] || { echo "nothing to unset: role '$R' is not mapped" >&2; exit 1; }
        TSV="$(tsv_delete "$TSV" role "$R")"
        write_policy "$TSV" "role '$R' unmapped (falls back to the session default)"
        ;;
      dispatch)
        R="${3:?role required}"
        flatten | awk -F'\t' '$1=="dispatch" { print $2 }' | grep -qx "$R" \
          || { echo "nothing to unset: no dispatch mapping for '$R'" >&2; exit 1; }
        TSV="$(tsv_delete "$TSV" dispatch "$R")"
        write_policy "$TSV" "dispatch mapping for '$R' removed (runs locally again)"
        ;;
      on_limit)
        if ! limit_present; then
          echo "nothing to unset: on_limit is not configured" >&2
          exit 1
        fi
        if [[ -z "${3:-}" ]]; then
          TSV="$(tsv_delete "$TSV" limit __present)"
          TSV="$(tsv_delete "$TSV" limit short)"
          TSV="$(tsv_delete "$TSV" limit long)"
          TSV="$(tsv_delete "$TSV" limit fallback)"
          TSV="$(tsv_delete "$TSV" limit backoff_minutes)"
          write_policy "$TSV" "on_limit block removed (automatic usage-limit actions disabled)"
        else
          KEY="$3"; require_limit_key "$KEY"
          limit_key_configured "$KEY" \
            || { echo "nothing to unset: on_limit has no '$KEY' value" >&2; exit 1; }
          TSV="$(tsv_delete "$TSV" limit "$KEY")"
          write_policy "$TSV" "on_limit: $KEY removed (present-block default applies)"
        fi
        ;;
      *) echo "unknown unset target '$KIND' (tier|role|dispatch|on_limit)" >&2; exit 2 ;;
    esac
    ;;

  update)
    ROLE=""; MODEL=""; EFFORT=""; CLI="claude"; SOLO=0
    shift  # past 'update'
    while (( $# )); do
      case "$1" in
        --cli) shift; CLI="${1:?--cli needs claude|codex|copilot|antigravity}" ;;
        --solo) SOLO=1 ;;
        -*) echo "unknown flag: $1" >&2; exit 2 ;;
        *) if [[ -z "$ROLE" ]]; then ROLE="$1"
           elif [[ -z "$MODEL" ]]; then MODEL="$1"
           elif [[ -z "$EFFORT" ]]; then EFFORT="$1"
           else echo "unexpected arg: $1" >&2; exit 2; fi ;;
      esac
      shift
    done
    [[ -n "$ROLE" && -n "$MODEL" ]] || { echo "usage: model-policy.sh update <role> <model> [<effort>] [--cli <cli>] [--solo]" >&2; exit 2; }
    require_cli "$CLI"
    validate_field "$CLI" model "$MODEL"
    if [[ -n "$EFFORT" ]]; then validate_field "$CLI" effort "$EFFORT"; fi
    T="$(role_tier "$ROLE")"
    [[ -n "$T" ]] || { echo "role '$ROLE' is not mapped to a tier — map it first: model-policy.sh set role $ROLE <tier> (tiers: $(flatten | awk -F'\t' '$1=="tier" { print $2 }' | sort -u | paste -sd, -))" >&2; exit 2; }
    siblings="$(flatten | awk -F'\t' -v t="$T" -v r="$ROLE" '$1=="role" && $3==t && $2!=r { print $2 }' | paste -sd, -)"
    TSV="$(flatten)"
    desc=()
    if (( SOLO )) && [[ -n "$siblings" ]]; then
      # Split the role onto its own tier: clone the shared tier under the
      # role's name, remap the role, and edit only the clone.
      NEW="$ROLE"
      require_name tier "$NEW"
      if flatten | awk -F'\t' '$1=="tier" { print $2 }' | grep -qx "$NEW"; then
        echo "cannot split: a tier named '$NEW' already exists — split manually (set tier / set role)" >&2; exit 2
      fi
      while IFS=$'\t' read -r key val; do
        [[ -n "$key" ]] || continue
        TSV="$(tsv_upsert "$TSV" tier "$NEW" "$key" "$val")"
      done < <(flatten | awk -F'\t' -v t="$T" '$1=="tier" && $2==t { print $3 "\t" $4 }')
      TSV="$(tsv_upsert "$TSV" role "$ROLE" "$NEW")"
      desc+=("role '$ROLE' split onto its own tier '$NEW' (cloned from '$T'; $siblings keep '$T')")
      T="$NEW"
    elif [[ -n "$siblings" ]]; then
      echo "  ${YELLOW}!${RESET} tier '$T' is shared — this also updates: $siblings (--solo to split the role off first)" >&2
    elif (( SOLO )); then
      echo "  ${DIM}· role '$ROLE' already has tier '$T' to itself — --solo not needed${RESET}" >&2
    fi
    TSV="$(tsv_upsert "$TSV" tier "$T" "${CLI}_model" "$MODEL")"
    desc+=("role '$ROLE' (tier '$T'): ${CLI}_model = $MODEL")
    if [[ -n "$EFFORT" ]]; then
      TSV="$(tsv_upsert "$TSV" tier "$T" "${CLI}_effort" "$EFFORT")"
      desc+=("role '$ROLE' (tier '$T'): ${CLI}_effort = $EFFORT")
    fi
    write_policy "$TSV" "${desc[@]}"
    ;;

  *)
    echo "unknown command: $CMD" >&2
    exit 2
    ;;
esac
