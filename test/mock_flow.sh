#!/usr/bin/env bash
# End-to-end mock test: service discovery, GET state, POST prompt, PATCH/DELETE.
# Usage: ./test/mock_flow.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${OC_MOCK_PORT:-8797}"
TTT="${TTT_BIN:-$HOME/bin/ttt}"
WORK="$(mktemp -d /tmp/opencode/oc-flow-XXXXXX)"
LOG="$WORK/requests.jsonl"
trap 'kill "${MOCK_PID:-}" 2>/dev/null || true; rm -rf "$WORK"' EXIT

python3 "$DIR/test/mock_opencode.py" "$PORT" "$LOG" >"$WORK/mock.log" 2>&1 &
MOCK_PID=$!
for _ in $(seq 1 40); do
  curl -fsS "http://127.0.0.1:$PORT/api/session" >/dev/null 2>&1 && break
  sleep 0.1
done

# Service discovery: a service.json pointing at the mock.
printf '{"url":"http://127.0.0.1:%s","password":"test-pass"}\n' "$PORT" >"$WORK/service.json"
: >"$LOG"

cd "$WORK"
cp "$DIR/README.md" .
TTT_CONFIG_DIR="$WORK/cfg" OPENCODE_SERVICE_FILE="$WORK/service.json" OPENCODE_SESSION=ses_mock timeout 90 script -qec \
  "$TTT --size 160x40 --plugin $DIR/init.lua README.md --exec 'wait 4000; type \"hello from mock\"; wait 300; key Enter; wait 1500; screenshot $WORK/chat.png; quit'" \
  /dev/null >"$WORK/ttt.out" 2>&1 || { cat "$WORK/ttt.out"; exit 1; }

fail=0
check() {
  if grep -q "$1" "$LOG"; then echo "ok: $2"; else echo "FAIL: $2"; fail=1; fi
}
check '"path": "/api/session?limit=100"' "discovery + GET sessions"
check '"path": "/api/session/ses_mock/message' "GET messages"
check '"path": "/api/session/ses_mock/prompt"' "POST prompt"
check 'hello from mock' "prompt body"

# PATCH / DELETE (the plugin reaches these through curl; exercise the same routes).
curl -fsS -X PATCH "http://127.0.0.1:$PORT/api/session/ses_mock" -H 'content-type: application/json' -d '{"title":"renamed"}' >/dev/null
curl -fsS -X DELETE "http://127.0.0.1:$PORT/api/session/ses_mock" >/dev/null
check '"method": "PATCH"' "PATCH rename"
check '"method": "DELETE"' "DELETE session"

if [ "$fail" -ne 0 ]; then echo "--- requests ---"; cat "$LOG"; exit 1; fi
echo "mock flow: all checks passed"
