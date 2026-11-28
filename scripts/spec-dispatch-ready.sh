#!/usr/bin/env bash
# spec-dispatch-ready.sh — conservatively prove a CLI can receive a fallback.
#
# Usage: spec-dispatch-ready.sh <claude|codex|copilot|antigravity> <plan|tasks|implement|retro>
#
# Exit: 0 = binary, role adapter, and read-only authentication probe are ready;
#       1 = unavailable (with one concise reason); 2 = bad usage.

set -u

HUB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HUB_DIR/scripts/lib.sh"

CLI="${1:-}"
ROLE="${2:-}"
if [[ $# -ne 2 || ! "$CLI" =~ ^(claude|codex|copilot|antigravity)$ || ! "$ROLE" =~ ^(plan|tasks|implement|retro)$ ]]; then
  echo "usage: $(basename "$0") <claude|codex|copilot|antigravity> <plan|tasks|implement|retro>" >&2
  exit 2
fi

BIN="$(cli_bin "$CLI")"
command -v "$BIN" >/dev/null 2>&1 || {
  echo "$CLI unavailable: binary not on PATH" >&2
  exit 1
}

case "$CLI" in
  # The home each CLI will itself use when an alternate one is selected.
  claude)      ADAPTER="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/sdd-$ROLE/SKILL.md" ;;
  codex)       ADAPTER="${CODEX_HOME:-$HOME/.codex}/skills/sdd-$ROLE/SKILL.md" ;;
  copilot)     ADAPTER="$HOME/.copilot/agents/sdd-$ROLE.agent.md" ;;
  antigravity) ADAPTER="$HOME/.gemini/config/skills/sdd-$ROLE/SKILL.md" ;;
esac
[[ -f "$ADAPTER" ]] || {
  echo "$CLI unavailable: missing $ROLE adapter ($ADAPTER)" >&2
  exit 1
}

if [[ -n "${SDD_DISPATCH_AUTH_CHECKER:-}" ]]; then
  [[ -x "$SDD_DISPATCH_AUTH_CHECKER" ]] || {
    echo "$CLI unavailable: auth checker is not executable" >&2
    exit 1
  }
  "$SDD_DISPATCH_AUTH_CHECKER" "$CLI" "$ROLE" >/dev/null 2>&1 || {
    echo "$CLI unavailable: authentication probe failed" >&2
    exit 1
  }
else
  case "$CLI" in
    claude)      claude auth status >/dev/null 2>&1 ;;
    codex)       codex login status >/dev/null 2>&1 ;;
    copilot)     copilot -p '/user show' --no-color --log-level error >/dev/null 2>&1 ;;
    antigravity) agy models </dev/null >/dev/null 2>&1 ;;
  esac || {
    echo "$CLI unavailable: authentication probe failed" >&2
    exit 1
  }
fi

echo "$CLI ready for $ROLE"
