#!/usr/bin/env bash
# install.sh — wire claude-openclaw-fix into your OpenClaw installation
#
# What this does:
#   1. Copy bin/claude-openclaw-fix.sh to ~/.local/bin/
#   2. Configure OpenClaw to use it as the claude-cli backend command
#   3. Restart the OpenClaw gateway
#
# Idempotent: safe to re-run after upgrades.

set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd)
SRC="$REPO_DIR/bin/claude-openclaw-fix.sh"
DEST_DIR="$HOME/.local/bin"
DEST="$DEST_DIR/claude-openclaw-fix.sh"

if [ ! -f "$SRC" ]; then
  echo "error: $SRC not found" >&2
  exit 1
fi

if ! command -v openclaw >/dev/null 2>&1; then
  echo "error: openclaw CLI not found on PATH" >&2
  echo "  install OpenClaw first: https://openclaw.ai" >&2
  exit 1
fi

if ! command -v claude >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/claude" ]; then
  echo "error: claude CLI not found on PATH or in ~/.local/bin/" >&2
  echo "  install Claude Code first and run 'claude /login'" >&2
  exit 1
fi

echo "==> Installing wrapper to $DEST"
mkdir -p "$DEST_DIR"
install -m 0755 "$SRC" "$DEST"

echo "==> Configuring OpenClaw cliBackends.claude-cli.command"
openclaw config set "agents.defaults.cliBackends.claude-cli.command" "$DEST" >/dev/null

echo "==> Restarting OpenClaw gateway"
if openclaw daemon status 2>/dev/null | grep -q "Service:"; then
  openclaw daemon restart
else
  echo "  (no daemon running; skipping restart — start it manually with 'openclaw daemon start')"
fi

echo
echo "Installed."
echo
echo "Next steps:"
echo "  1. Set Mori (or any agent) to use claude-cli:"
echo "       openclaw config set agents.list.0.model claude-cli/claude-sonnet-4-6"
echo "       openclaw config set agents.defaults.models.\"claude-cli/claude-sonnet-4-6\" '{}' --json"
echo "       openclaw daemon restart"
echo "  2. Send a test message and check the wrapper log:"
echo "       tail -f \"\${XDG_STATE_HOME:-\$HOME/.local/state}/claude-openclaw-fix.log\""
echo "       Each call should log 'rewritten=1'."
echo "  3. Run ./verify.sh for a fully automated end-to-end check."
