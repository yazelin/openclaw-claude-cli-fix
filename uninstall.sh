#!/usr/bin/env bash
# uninstall.sh — revert claude-openclaw-fix
#
# 1. Restore cliBackends.claude-cli.command to plain `claude`
# 2. Remove ~/.local/bin/claude-openclaw-fix.sh
# 3. Restart gateway

set -euo pipefail

DEST="$HOME/.local/bin/claude-openclaw-fix.sh"

echo "==> Restoring cliBackends.claude-cli.command to plain claude"
CLAUDE_BIN=$(command -v claude 2>/dev/null || echo "$HOME/.local/bin/claude")
if command -v openclaw >/dev/null 2>&1; then
  openclaw config set "agents.defaults.cliBackends.claude-cli.command" "$CLAUDE_BIN" >/dev/null
fi

echo "==> Removing $DEST"
rm -f "$DEST"

echo "==> Restarting OpenClaw gateway"
if command -v openclaw >/dev/null 2>&1 && openclaw daemon status 2>/dev/null | grep -q "Service:"; then
  openclaw daemon restart
fi

echo
echo "Uninstalled. Note: with the wrapper removed, OpenClaw → claude-cli will"
echo "fail with 402 'out of extra usage' again whenever the heartbeat phrase"
echo "appears in the system prompt."
