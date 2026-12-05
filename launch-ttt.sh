#!/usr/bin/env bash
# Launch TTT with the opencode-chat plugin (global plugin dir; permissions prompt shown normally).
# Usage: ./launch-ttt.sh [--headless-smoke] [--isolated]
#   --headless-smoke  run headless screenshot smoke and exit
#   --isolated        use /tmp/ttt-test config dir instead of ~/.config/ttt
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

# Ensure bridge/syncer are up (plugin transport); do not start duplicates blindly.
if ! curl -fsS http://127.0.0.1:4097/health >/dev/null 2>&1; then
  echo "Bridge not running at :4097; starting…"
  (cd "$DIR" && nohup node oc-bridge.mjs > /tmp/opencode/oc-bridge.log 2>&1 &)
fi
if ! pgrep -f "oc-sync.mjs" >/dev/null 2>&1; then
  echo "Syncer not running; starting…"
  (cd "$DIR" && nohup node oc-sync.mjs > /tmp/opencode/oc-sync.log 2>&1 &)
fi

if [ "$MODE" = "smoke" ]; then
  rm -rf /tmp/ttt-test && mkdir -p /tmp/ttt-test
  TTT_CONFIG_DIR=/tmp/ttt-test "$TTT_BIN" --size 160x40 --plugin "$DIR/init.lua" "$DIR/README.md" \
    --exec "wait 1500; panel plugin.opencode-chat; wait 500; screenshot /tmp/oc.png; quit"
  echo "Smoke screenshot: /tmp/oc.png"
elif [ "$MODE" = "isolated" ]; then
  echo "Launching TTT (isolated config: $CONFIG) with plugin dir $DIR"
  TTT_CONFIG_DIR="$CONFIG" "$TTT_BIN" --plugin "$DIR/init.lua" "$DIR/README.md"
else
  echo "Launching TTT with global plugin ($DIR). Approve permissions prompt if shown."
  TTT_CONFIG_DIR="$CONFIG" "$TTT_BIN" "$DIR/README.md"
fi
