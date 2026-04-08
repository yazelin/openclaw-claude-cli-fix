#!/usr/bin/env bash
# verify.sh — end-to-end smoke test
#
# Sends one trivial prompt through `openclaw agent --local` (or via
# the gateway if running) and verifies:
#   1. The wrapper was invoked (log contains a fresh 'rewritten' line)
#   2. The reply came back from provider=claude-cli (not a fallback)
#   3. The reply is non-empty
#
# Run after install.sh and after setting your agent's model to claude-cli/*.

set -uo pipefail

LOG="${CLAUDE_OPENCLAW_FIX_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/claude-openclaw-fix.log}"
SESSION_ID="claude-openclaw-fix-verify-$(date +%s)"

if ! command -v openclaw >/dev/null 2>&1; then
  echo "error: openclaw CLI not found on PATH" >&2
  exit 1
fi

# Snapshot wrapper log so we can detect new lines added by this run
LOG_SIZE_BEFORE=0
[ -f "$LOG" ] && LOG_SIZE_BEFORE=$(stat -c %s "$LOG" 2>/dev/null || stat -f %z "$LOG" 2>/dev/null || echo 0)

OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT

echo "==> Sending test prompt via openclaw agent (session=$SESSION_ID)"
openclaw agent --session-id "$SESSION_ID" --message "Reply with exactly: VERIFY_OK" --json 1>"$OUT" 2>/dev/null
EXIT=$?

if [ $EXIT -ne 0 ]; then
  echo "FAIL: openclaw agent exited with $EXIT" >&2
  exit 2
fi

PROVIDER=$(python3 -c "
import json
d = json.load(open('$OUT'))
m = d.get('result', {}).get('meta', {}).get('agentMeta', {})
print(m.get('provider', ''))
" 2>/dev/null)

REPLY=$(python3 -c "
import json
d = json.load(open('$OUT'))
p = d.get('result', {}).get('payloads') or []
print(p[0].get('text', '') if p else '')
" 2>/dev/null)

LOG_SIZE_AFTER=0
[ -f "$LOG" ] && LOG_SIZE_AFTER=$(stat -c %s "$LOG" 2>/dev/null || stat -f %z "$LOG" 2>/dev/null || echo 0)

echo "  provider: ${PROVIDER:-<empty>}"
echo "  reply:    ${REPLY:0:120}"
echo "  log grew: $((LOG_SIZE_AFTER - LOG_SIZE_BEFORE)) bytes"

PASS=1
if [ "$PROVIDER" != "claude-cli" ]; then
  echo "FAIL: provider was '$PROVIDER', expected 'claude-cli' (did the agent fall back?)" >&2
  PASS=0
fi
if [ -z "$REPLY" ]; then
  echo "FAIL: reply was empty (Anthropic likely 402'd; wrapper not effective?)" >&2
  PASS=0
fi
if [ "$LOG_SIZE_AFTER" -le "$LOG_SIZE_BEFORE" ]; then
  echo "FAIL: wrapper log did not grow (wrapper not invoked?)" >&2
  PASS=0
fi

if [ $PASS -eq 1 ]; then
  echo
  echo "PASS — Mori is talking to Claude via your subscription."
  exit 0
fi
exit 3
