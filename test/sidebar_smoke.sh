#!/usr/bin/env bash
# Smoke-render the OpenCode sidebar panel on its own and screenshot it.
# Usage: ./test/sidebar_smoke.sh [/tmp/out.png]
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-/tmp/opencode/sidebar.png}"
WORK="$(mktemp -d /tmp/opencode/oc-sidebar-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
python3 - "$DIR/init.lua" "$WORK/init.lua" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()
a = s.index('  bottom = {')
b = s.index('  commands = cmds', a)
open(dst, 'w').write(s[:a] + s[b:] + '\nttt.set_interval(300, function() pcall(ttt.focus_panel, "sidebar") end)\n')
PY
cp "$DIR/README.md" "$WORK/README.md"
cd "$WORK"
TTT_CONFIG_DIR="$WORK/cfg" timeout 60 script -qec "ttt --size 160x40 --plugin ./init.lua README.md --exec 'wait 4000; screenshot $OUT; quit'" /dev/null >"$WORK/run.out" 2>&1 || { cat "$WORK/run.out"; exit 1; }
echo "sidebar screenshot: $OUT"
