#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

echo "== luac =="
luac -p init.lua
echo "ok"

echo "== mock server =="
python3 -m py_compile test/mock_opencode.py test/derive_coords.py
echo "ok"

echo "== mock flow =="
./test/mock_flow.sh

echo "== menu flow =="
./test/menu_flow.sh

if command -v lua >/dev/null 2>&1; then
  echo "== logic == "
  lua test/logic_test.lua
fi

echo "== ghost flow =="
./test/ghost_flow.sh

echo "== tab timer harness =="
./test/tab_timer_harness.sh

if command -v luacheck >/dev/null 2>&1; then
  echo "== luacheck =="
  luacheck init.lua --config .luacheckrc
  echo "ok"
else
  echo "== luacheck == (skip: not installed)"
fi

if command -v stylua >/dev/null 2>&1; then
  echo "== stylua =="
  stylua --check init.lua
  echo "ok"
else
  echo "== stylua == (skip: not installed)"
fi
