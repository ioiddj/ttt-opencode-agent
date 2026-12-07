#!/usr/bin/env bash
# Open a new xterm window running TTT with the ttt-opencode-agent plugin.
# Usage:
#   ./launch-ttt-xterm.sh                 # normal window (global plugin)
#   ./launch-ttt-xterm.sh --isolated      # isolated TTT_CONFIG_DIR
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ARGS=("$@")
if ! command -v xterm >/dev/null 2>&1; then
  echo "xterm not found; falling back to current terminal." >&2
  exec "$DIR/launch-ttt.sh" "${ARGS[@]}"
fi
setsid xterm -title "TTT click-test: ttt-opencode-agent" -e \
  bash -lc "cd '$DIR' && ./launch-ttt.sh ${ARGS[*]:-}; echo; echo 'TTT exited. Press Enter to close.'; read -r _" \
  >/dev/null 2>&1 &
echo "Opened xterm window (TTT click-test)."
