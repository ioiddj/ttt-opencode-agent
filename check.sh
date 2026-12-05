#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

echo "== luac =="
luac -p init.lua
echo "ok"

echo "== node =="
node --check oc-bridge.mjs
node --check oc-sync.mjs
echo "ok"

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
