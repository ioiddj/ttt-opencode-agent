#!/usr/bin/env bash
set -euo pipefail
DIR="${OC_PLUGIN_DIR:-$HOME/.config/ttt/plugins/opencode-chat}"
REPO="https://github.com/kubilaykadirx/opencode-chat.git"
NO_START=0
for arg in "$@"; do
  case "$arg" in
    --no-start) NO_START=1 ;;
    --dir) shift; DIR="$1" ;;
  esac
done
mkdir -p "$(dirname "$DIR")"
if [ -d "$DIR/.git" ]; then
  echo "Updating existing plugin at $DIR"
  git -C "$DIR" pull --ff-only
else
  echo "Installing plugin to $DIR"
  git clone "$REPO" "$DIR"
fi
cd "$DIR"
chmod +x check.sh 2>/dev/null || true
if [ "$NO_START" != "1" ]; then
  export OPENCODE_URL="${OPENCODE_URL:-http://127.0.0.1:4096}"
  export OPENCODE_SERVER_USERNAME="${OPENCODE_SERVER_USERNAME:-opencode}"
  export OPENCODE_SERVER_PASSWORD="${OPENCODE_SERVER_PASSWORD:-}"
  export OC_STATE_FILE="${OC_STATE_FILE:-$DIR/state.json}"
  export OC_REQ_FILE="${OC_REQ_FILE:-$DIR/req.json}"
  mkdir -p /tmp/opencode
  if curl -fsS http://127.0.0.1:4097/health >/dev/null 2>&1; then
    echo "Bridge already running at http://127.0.0.1:4097"
  else
    nohup node oc-bridge.mjs > /tmp/opencode/oc-bridge.log 2>&1 &
    echo "Started oc-bridge.mjs (pid $!, log /tmp/opencode/oc-bridge.log)"
  fi
  # Kill stale syncers with old code (duplicate writers regrow state)
  pgrep -f "oc-sync.mjs" >/dev/null 2>&1 && pkill -f "oc-sync.mjs" || true
  nohup node oc-sync.mjs > /tmp/opencode/oc-sync.log 2>&1 &
  echo "Started oc-sync.mjs (pid $!, log /tmp/opencode/oc-sync.log)"
fi
cat <<'MSG'
Installed. Next:
  1) Open your OpenCode server (default http://127.0.0.1:4096)
  2) Start/reload TTT and click Allow for the OpenCode Chat permissions prompt
  3) Open the OpenCode sidebar, click Refresh, open a session, send a prompt
Logs: /tmp/opencode/oc-bridge.log , /tmp/opencode/oc-sync.log
MSG
