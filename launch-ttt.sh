#!/usr/bin/env bash
# Launch TTT with the OpenCode Agent plugin.
# Usage: ./launch-ttt.sh [--isolated] [--headless-smoke]
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
TTT_BIN="${TTT_BIN:-$HOME/bin/ttt}"
CONFIG="${TTT_CONFIG_DIR:-$HOME/.config/ttt}"
MODE="normal"
for arg in "$@"; do
  case "$arg" in
    --headless-smoke) MODE="smoke" ;;
    --isolated) CONFIG="/tmp/ttt-test"; MODE="isolated" ;;
  esac
done
mkdir -p "$CONFIG"
if [ ! -f "$DIR/init.lua" ] || [ ! -f "$DIR/plugin.ttt.json" ]; then
  echo "Plugin not found in $DIR" >&2; exit 1
fi
if [ "$MODE" = "smoke" ]; then
  rm -rf /tmp/ttt-test && mkdir -p /tmp/ttt-test
  TTT_CONFIG_DIR=/tmp/ttt-test "$TTT_BIN" --size 160x40 --plugin "$DIR/init.lua" "$DIR/README.md" \
    --exec "wait 1500; panel plugin.init; wait 500; screenshot /tmp/oc.png; quit"
  echo "Smoke screenshot: /tmp/oc.png"
else
  TTT_CONFIG_DIR="$CONFIG" "$TTT_BIN" "$DIR/README.md"
fi
