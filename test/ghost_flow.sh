#!/usr/bin/env bash
# Deterministic ghost-text flow: OC_STUB_COMPLETION replaces the model call.
# Positive: the env stub and the OC_STUB_COMPLETION_FILE stub are each accepted with Tab.
# Negative: with no stub configured (and a decoy at the old default path),
# Tab must not insert stub text.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
TTT="${TTT_BIN:-$HOME/bin/ttt}"
WORK="$(mktemp -d /tmp/opencode/oc-ghost-XXXXXX)"
DECOY=/tmp/opencode/oc-stub-completion.txt
trap 'rm -rf "$WORK"; rm -f "$DECOY"' EXIT

run_case() {
  local name="$1"; shift
  local dir="$WORK/$name"
  mkdir -p "$dir"
  printf 'local function greet(name)\n' >"$dir/sample.lua"
  ( cd "$dir" && "$@" timeout 90 script -qec \
    "$TTT --size 160x40 --plugin $DIR/init.lua sample.lua --exec 'wait 3000; key ctrl+k g; wait 1500; screenshot $dir/ghost.png; key Tab; wait 800; key Ctrl+S; wait 500; quit'" \
    /dev/null >"$dir/ttt.out" 2>&1 ) || { cat "$dir/ttt.out"; echo "ghost flow ($name): FAIL (ttt exited nonzero)"; exit 1; }
}

# Positive: env stub.
run_case env-stub env "OC_STUB_COMPLETION=local stub_value = 42
-- ENV_STUB_MARKER" TTT_CONFIG_DIR="$WORK/env-stub/cfg" OPENCODE_SERVICE_FILE="$WORK/none.json"
grep -q ENV_STUB_MARKER "$WORK/env-stub/sample.lua" || { echo "ghost flow: FAIL (env stub suggestion not accepted)"; exit 1; }

# Positive: file stub, read only because OC_STUB_COMPLETION_FILE points at it.
printf 'local from_file = 7\n-- FILE_STUB_MARKER\n' >"$WORK/stub-file.txt"
run_case file-stub env OC_STUB_COMPLETION_FILE="$WORK/stub-file.txt" TTT_CONFIG_DIR="$WORK/file-stub/cfg" OPENCODE_SERVICE_FILE="$WORK/none.json"
grep -q FILE_STUB_MARKER "$WORK/file-stub/sample.lua" || { echo "ghost flow: FAIL (file stub suggestion not accepted)"; exit 1; }

# Negative: no stub env, no stub file env -> nothing leaks, even when a stub file
# sits at the path the old code read unconditionally.
printf 'local leaked = 1\n-- DEFAULT_FILE_MARKER\n' >"$DECOY"
run_case no-stub env -u OC_STUB_COMPLETION -u OC_STUB_COMPLETION_FILE TTT_CONFIG_DIR="$WORK/no-stub/cfg" OPENCODE_SERVICE_FILE="$WORK/none.json"
if grep -q DEFAULT_FILE_MARKER "$WORK/no-stub/sample.lua"; then
  echo "ghost flow: FAIL (stub leaked into normal use)"; exit 1
fi

echo "ghost flow: PASS (env and file stubs accepted via Tab; no leak without a stub)"
