# Runbook

## Quick start
```sh
curl -fsSL https://github.com/kubilaykadirx/ttt-opencode-agent/raw/main/install.sh | bash
```
Start/reload TTT, Allow permissions, open the `OpenCode` sidebar or `Ctrl+K O`.

## Startup
1. OpenCode server running locally.
2. TTT loads the plugin; it discovers the server from `~/.local/state/opencode/service.json`.
3. First request resolves the connection; the sidebar badge shows `●` when connected.

## Env
`OPENCODE_URL`, `OPENCODE_SERVER_USERNAME`, `OPENCODE_SERVER_PASSWORD`, `OPENCODE_SESSION`.

## Network scope
`network.http` defaults to `127.0.0.1` and `localhost`. For a remote server:
```sh
./install.sh --hosts my-server.example.com
```
or edit the `network.http` list in `plugin.ttt.json` and approve the plugin again.

## Troubleshooting
- **offline** → server not running, or URL/password wrong. Check `OPENCODE_URL` and `service.json`.
- **Permission prompt reappears** → the manifest changed; review and Allow (stored in `~/.config/ttt/plugins.ttt.json`).
- **Nothing happens on Send** → no active session; open one in the sidebar first.
- **Plugin error in Output** → `Ctrl+K R` to refresh, or Plugins: Reload.

## Testing
```sh
./check.sh
python3 test/mock_opencode.py 8797 /tmp/opencode/mock-requests.jsonl &
TTT_CONFIG_DIR=/tmp/ttt-test ttt --size 160x40 --plugin ./init.lua README.md \
  --exec "wait 1500; panel plugin.init; wait 500; screenshot /tmp/oc.png; quit"
```
