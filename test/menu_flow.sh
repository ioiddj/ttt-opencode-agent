#!/usr/bin/env bash
# Drive the real sidebar tree menu: Shift+Enter, keyboard selection and a
# mouse click on a menu item. Asserts the resulting PATCH/DELETE requests.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${OC_MOCK_PORT:-8797}"
TTT="${TTT_BIN:-$HOME/bin/ttt}"
WORK="$(mktemp -d /tmp/opencode/oc-menu-XXXXXX)"
LOG="$WORK/requests.jsonl"
trap 'kill "${MOCK_PID:-}" 2>/dev/null || true; rm -rf "$WORK"' EXIT

python3 "$DIR/test/mock_opencode.py" "$PORT" "$LOG" >"$WORK/mock.log" 2>&1 &
MOCK_PID=$!
for _ in $(seq 1 40); do
  curl -fsS "http://127.0.0.1:$PORT/api/session" >/dev/null 2>&1 && break
  sleep 0.1
done
printf '{"url":"http://127.0.0.1:%s","password":"test-pass"}\n' "$PORT" >"$WORK/service.json"
: >"$LOG"

cd "$WORK"
cp "$DIR/README.md" .
# Menu rows for the first session: Open, Rename, ---, Archive, Delete.
# Click coordinates are derived from rendered screenshots (test/derive_coords.py):
# first the session row, then the open menu's Archive item. The hover must
# precede the click on the same cell: bare click synthesis never sets the
# menu item's hover state, so the item never activates.
run_ttt() {
  TTT_CONFIG_DIR="$WORK/cfg" OPENCODE_SERVICE_FILE="$WORK/service.json" timeout 120 script -qec \
    "$TTT --size 160x40 --plugin $DIR/init.lua README.md --exec '$1'" \
    /dev/null >"$WORK/ttt.out" 2>&1 || { cat "$WORK/ttt.out"; exit 1; }
}

SIDEBAR="key Ctrl+P; wait 500; type Show sidebar; wait 500; key Enter; wait 1500"

# Phase A: locate the session row.
run_ttt "wait 4000; $SIDEBAR; screenshot $WORK/sidebar.txt; quit"
read SX SY <<<"$(python3 "$DIR/test/derive_coords.py" "$WORK/sidebar.txt" "Mock session" 10 29)"

# Phase B: locate Archive in the open menu.
run_ttt "wait 4000; $SIDEBAR; click $SX $SY; wait 400; key Shift+Enter; wait 600; screenshot $WORK/menu.txt; quit"
read AX AY <<<"$(python3 "$DIR/test/derive_coords.py" "$WORK/menu.txt" "Archive" 3 32)"
echo "derived coords: session=($SX,$SY) archive=($AX,$AY)"

# Keyboard rename + delete, mouse archive, all through the real tree menu.
run_ttt "wait 4000; $SIDEBAR; click $SX $SY; wait 400; key Shift+Enter; wait 500; key Down; key Enter; wait 1000; type renamed-by-menu; wait 300; key Enter; wait 1800; click $SX $SY; wait 400; key Shift+Enter; wait 500; hover $AX $AY; wait 500; click $AX $AY; wait 1800; click $SX $SY; wait 400; key Shift+Enter; wait 500; key Down; key Down; key Down; key Enter; wait 1000; key Tab; key Enter; wait 1800; quit"

fail=0
check() { if grep -q "$1" "$LOG"; then echo "ok: $2"; else echo "FAIL: $2"; fail=1; fi; }
check '"method": "PATCH"' "menu rename issues PATCH"
check 'renamed-by-menu' "keyboard menu rename carries the title"
check '"method": "DELETE"' "menu delete issues DELETE"
check 'archived' "hover+click on Archive issues PATCH archived"

patch_line=$(grep -n '"method": "PATCH"' "$LOG" | head -1 | cut -d: -f1 || true)
if [ -n "$patch_line" ] && tail -n +"$patch_line" "$LOG" | grep -q '"path": "/api/session?limit=100"'; then
  echo "ok: sidebar refresh after menu action"
else
  echo "FAIL: sidebar refresh after menu action"; fail=1
fi

if [ "$fail" -ne 0 ]; then echo "--- requests ---"; cat "$LOG"; exit 1; fi
echo "menu flow: all checks passed"
