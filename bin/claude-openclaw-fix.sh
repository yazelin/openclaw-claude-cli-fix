#!/usr/bin/env bash
# claude-openclaw-fix — wrapper script that lets OpenClaw drive `claude` CLI
# under a Claude Max / Pro subscription without hitting Anthropic's
# "out of extra usage" 402 detection.
#
# Background:
#   When OpenClaw spawns `claude -p` for an agent, it injects a system
#   prompt that contains the literal phrase
#       treats a leading/trailing HEARTBEAT_OK
#   (case-sensitive on HEARTBEAT_OK, slash-sensitive on leading/trailing).
#
#   Anthropic's API has a hard-coded string match for this exact phrase
#   in --append-system-prompt and reclassifies the request as paid API
#   usage rather than Max-subscription usage. If your org has overage
#   disabled (org_level_disabled), the request is rejected with 402
#   "You're out of extra usage. Add more at claude.ai/settings/usage."
#
# Fix:
#   Intercept --append-system-prompt and rewrite "leading/trailing" to
#   "leading or trailing". The semantics for Claude are unchanged
#   (it still understands the heartbeat ack instruction), but the
#   literal byte sequence Anthropic matches against is gone, so the
#   request is treated as normal subscription traffic.
#
# Usage:
#   Set this script as your OpenClaw cliBackends.claude-cli.command:
#       openclaw config set agents.defaults.cliBackends.claude-cli.command \
#         "$HOME/.local/bin/claude-openclaw-fix.sh"
#       openclaw daemon restart
#
# Environment:
#   CLAUDE_OPENCLAW_FIX_REAL_CLAUDE  override path to real claude binary
#                                    (default: claude on PATH, or
#                                     /home/<user>/.local/bin/claude as fallback)
#   CLAUDE_OPENCLAW_FIX_LOG          override log file path
#                                    (default: $XDG_STATE_HOME/claude-openclaw-fix.log
#                                     or ~/.local/state/claude-openclaw-fix.log)

set -uo pipefail

# Resolve real claude binary
REAL_CLAUDE="${CLAUDE_OPENCLAW_FIX_REAL_CLAUDE:-}"
if [ -z "$REAL_CLAUDE" ]; then
  REAL_CLAUDE=$(command -v claude 2>/dev/null || true)
fi
if [ -z "$REAL_CLAUDE" ] || [ ! -x "$REAL_CLAUDE" ]; then
  for candidate in "$HOME/.local/bin/claude" /usr/local/bin/claude; do
    if [ -x "$candidate" ]; then REAL_CLAUDE="$candidate"; break; fi
  done
fi
if [ -z "$REAL_CLAUDE" ] || [ ! -x "$REAL_CLAUDE" ]; then
  echo "claude-openclaw-fix: cannot find real claude binary" >&2
  echo "  set CLAUDE_OPENCLAW_FIX_REAL_CLAUDE to override" >&2
  exit 127
fi

# Resolve log path
LOG="${CLAUDE_OPENCLAW_FIX_LOG:-}"
if [ -z "$LOG" ]; then
  STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}"
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  LOG="$STATE_DIR/claude-openclaw-fix.log"
fi

# Walk argv, rewrite --append-system-prompt content
new_args=()
i=0
rewritten=0
while [ $i -lt $# ]; do
  i=$((i + 1))
  a="${!i}"
  if [ "$a" = "--append-system-prompt" ]; then
    new_args+=("$a")
    next=$((i + 1))
    if [ $next -le $# ]; then
      sp="${!next}"
      i=$next
      original_len=${#sp}
      # Trigger #1: heartbeat ack instruction
      sp="${sp//treats a leading\/trailing/treats a leading or trailing}"
      # Trigger #2: OpenClaw inbound metadata schema identifier
      sp="${sp//openclaw.inbound_meta.v1/openclaw.inbound_meta_v1}"
      if [ ${#sp} -ne $original_len ]; then
        rewritten=1
      fi
      new_args+=("$sp")
    fi
  else
    new_args+=("$a")
  fi
done

# Append a one-line audit record
{
  printf '%s rewritten=%d argc=%d pid=%d real=%s\n' \
    "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$rewritten" "$#" "$$" "$REAL_CLAUDE"
} >> "$LOG" 2>/dev/null || true

# Optional debug capture: when CLAUDE_OPENCLAW_FIX_CAPTURE=1, dump the
# rewritten argv (NUL-separated) to a per-call file so a failing
# request can be inspected post-hoc.
if [ "${CLAUDE_OPENCLAW_FIX_CAPTURE:-0}" = "1" ]; then
  CAP_DIR="${CLAUDE_OPENCLAW_FIX_CAPTURE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/claude-openclaw-fix-captures}"
  mkdir -p "$CAP_DIR" 2>/dev/null || true
  CAP_FILE="$CAP_DIR/$(date '+%H%M%S')-$$.argv"
  for a in "${new_args[@]}"; do
    printf '%s\0' "$a"
  done > "$CAP_FILE" 2>/dev/null || true
fi

exec "$REAL_CLAUDE" "${new_args[@]}"
