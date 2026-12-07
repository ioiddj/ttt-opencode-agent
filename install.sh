#!/usr/bin/env bash
set -euo pipefail
DIR="${OC_PLUGIN_DIR:-$HOME/.config/ttt/plugins/ttt-opencode-agent}"
REPO="https://github.com/kubilaykadirx/ttt-opencode-agent.git"
HOSTS="${OC_NET_HOSTS:-}"
for arg in "$@"; do
  case "$arg" in
    --dir) shift; DIR="$1" ;;
    --hosts) shift; HOSTS="$1" ;;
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
chmod +x "$DIR/check.sh" 2>/dev/null || true
if [ -n "$HOSTS" ]; then
  python3 - "$DIR/plugin.ttt.json" "$HOSTS" <<'PY'
import json, sys
path, hosts = sys.argv[1], sys.argv[2]
hosts = [h.strip() for h in hosts.split(",") if h.strip()]
man = json.load(open(path))
man.setdefault("permissions", {})["network.http"] = hosts
json.dump(man, open(path, "w"), indent=2)
print("network.http scope:", ", ".join(hosts))
PY
fi
cat <<'MSG'
Installed. Next:
  1) Start/reload TTT
  2) Allow the OpenCode Agent permissions prompt (editor + HTTP hosts)
  3) Open the OpenCode sidebar or press Ctrl+K O
The plugin talks to the OpenCode server directly; no bridge or syncer is needed.
For a non-local server: ./install.sh --hosts my-server.example.com
MSG
