# opencode-chat runbook

## What this plugin needs
- TTT plugin: `~/.config/ttt/plugins/opencode-chat/` (`plugin.ttt.json`, `init.lua`).
- OpenCode server (default `http://127.0.0.1:4096`, auto-tries `/api`).
- `oc-sync.mjs` (writes compact state for TTT to render) and `oc-bridge.mjs` (serves state + POST proxy).

This TTT 1.14.0 build has broken/unavailable `ttt.fs`, `net.get` returns nil, and `sys.exec/sys.exec_async` not callable. The plugin therefore loads state via `oc-bridge.mjs` `GET /state` (local HTTP) and uses the bridge for POSTs.

## Environment
- `OPENCODE_URL` / `OPENCODE_SERVER` (default `http://127.0.0.1:4096`)
- `OPENCODE_SERVER_USERNAME` (default `opencode`)
- `OPENCODE_SERVER_PASSWORD` (required if server auth enabled)
- `OC_BRIDGE_URL` (default `http://127.0.0.1:4097`)
- `OC_STATE_FILE` (default `<plugin-dir>/state.json`)
- `OC_REQ_FILE` (default `<plugin-dir>/req.json`)
- `OC_POLL_MS` (syncer poll, default 1500)

## Startup order
1. Start OpenCode server (reachable at `OPENCODE_URL`).
2. Start bridge (serves state + POST proxy):
   ```sh
   cd ~/.config/ttt/plugins/opencode-chat
   OPENCODE_URL=http://127.0.0.1:4096/api OPENCODE_SERVER_PASSWORD='<pass>' \
     OC_STATE_FILE="$PWD/state.json" node oc-bridge.mjs > /tmp/oc-bridge.log 2>&1 &
   ```
3. Start syncer (polls OpenCode, writes compact `state.json`, handles queued POST reqs):
   ```sh
   cd ~/.config/ttt/plugins/opencode-chat
   OPENCODE_URL=http://127.0.0.1:4096/api OPENCODE_SERVER_PASSWORD='<pass>' \
     OC_STATE_FILE="$PWD/state.json" OC_REQ_FILE="$PWD/req.json" \
     node oc-sync.mjs > /tmp/oc-sync.log 2>&1 &
   ```
4. Start/reload TTT. Approve plugin permissions when prompted.

## Smoke test (headless)
```sh
TTT_CONFIG_DIR=/tmp/ttt-test /home/user/bin/ttt --size 160x40 \
  --plugin ~/.config/ttt/plugins/opencode-chat/init.lua README.md \
  --exec "wait 1500; panel plugin.opencode-chat; wait 500; screenshot /tmp/oc.png; quit"
```
Note: `--plugin` bypasses the permission approval dialog; normal global-plugin load does not.

## Troubleshooting
- **`state bridge res type=nil` / no sessions**: bridge not running or not reachable at `OC_BRIDGE_URL`; check `curl -s http://127.0.0.1:4097/health`.
- **`state unreadable ... filesystem API not available`**: expected on TTT 1.14.0; use bridge `/state` path (default).
- **Send/New does nothing**: bridge not running (POST fallback) or syncer not handling `req.json`; check `/tmp/oc-bridge.log`, `/tmp/oc-sync.log`.
- **Permission prompt reappears**: `plugin.ttt.json` permissions changed; review and Allow. Approvals stored in `~/.config/ttt/plugins.ttt.json` (`grantsVersion`).
- **High latency**: confirm no old plugin version; current plugin throttles state reads (3s), caps rendered messages (60), avoids per-keystroke network/redraw. Large legacy `state.json` is compacted by current `oc-sync.mjs`.
- **Auth errors**: set `OPENCODE_SERVER_PASSWORD` for both bridge and syncer.
