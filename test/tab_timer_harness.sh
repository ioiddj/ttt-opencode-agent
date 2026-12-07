#!/usr/bin/env bash
# Deterministic harness: a tab opened from inside a timer/poll callback
# ("Write tests" -> deferred open_tab) must actually render.
# No live model: test/mock_opencode.py synthesizes the assistant reply.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${OC_MOCK_PORT:-8811}"
TTT="${TTT_BIN:-$HOME/bin/ttt}"
WORK="$(mktemp -d /tmp/opencode/oc-tab-timer-XXXXXX)"
LOG="$WORK/requests.jsonl"
trap 'kill "${MOCK_PID:-}" 2>/dev/null || true; rm -rf "$WORK"' EXIT

python3 "$DIR/test/mock_opencode.py" "$PORT" "$LOG" >"$WORK/mock.log" 2>&1 &
MOCK_PID=$!
ready=
for _ in $(seq 1 40); do
  if curl -fsS "http://127.0.0.1:$PORT/api/session" >/dev/null 2>&1; then ready=1; break; fi
  sleep 0.1
done
if [ -z "$ready" ]; then cat "$WORK/mock.log"; echo "tab timer harness: FAIL (mock server did not start)"; exit 1; fi

cd "$WORK"
cp "$DIR/README.md" .
# wait-for fails (nonzero) if the tab never renders the mock's generated test
# content, so this exits 0 only when the Tests tab actually rendered.
TTT_CONFIG_DIR="$WORK/cfg" OPENCODE_URL="http://127.0.0.1:$PORT" OPENCODE_SESSION=ses_mock timeout 90 script -qec \
  "$TTT --size 160x40 --plugin $DIR/init.lua README.md --exec 'wait 4000; key Ctrl+P; wait 500; type Write tests; wait 500; key Enter; wait-for local t = {} timeout=15000; quit'" \
  /dev/null >"$WORK/ttt.out" 2>&1 || { cat "$WORK/ttt.out"; echo "tab timer harness: FAIL (Tests tab did not render)"; exit 1; }

echo "tab timer harness: PASS (Tests tab rendered)"
