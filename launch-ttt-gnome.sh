#!/usr/bin/env bash
# Open a new GNOME Terminal window running TTT with the ttt-opencode-agent plugin.
# Usage:
#   ./launch-ttt-gnome.sh                 # normal window (global plugin)
#   ./launch-ttt-gnome.sh --isolated      # isolated TTT_CONFIG_DIR
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ARGS=("$@")
gnome-terminal --title="TTT click-test: ttt-opencode-agent" --working-directory="$DIR" \
  -- bash -lc '
    ./launch-ttt.sh "$@"
    echo; echo "TTT exited (code $?). Press Enter to close."; read -r _
  ' _ "${ARGS[@]}"
echo "Opened GNOME Terminal window (TTT click-test)."
