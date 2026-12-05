# opencode-chat runbook

## Quick start
```sh
curl -fsSL https://github.com/kubilaykadirx/opencode-chat/raw/main/install.sh | bash
```
Then start/reload TTT, Allow permissions, open `OpenCode` sidebar.

## Startup order
1. OpenCode server at `OPENCODE_URL` (default `http://127.0.0.1:4096`).
2. `oc-bridge.mjs` (`OC_BRIDGE_URL` default `http://127.0.0.1:4097`).
3. `oc-sync.mjs` (writes `state.json`, capped ≤2MB).

## Env
`OPENCODE_URL`, `OPENCODE_SERVER_USERNAME`, `OPENCODE_SERVER_PASSWORD`, `OC_BRIDGE_URL`, `OC_STATE_FILE`, `OC_REQ_FILE`, `OC_POLL_MS`.

## Troubleshooting
- `state too large`/empty → kill duplicate `oc-sync.mjs` (lock `state.json.lock`); keep one writer.
- `filesystem API not available` / net nil → expected on TTT 1.14.0; use bridge `/state` + `/proxy`.
- Permission prompt reappears → manifest changed; review + Allow (stored in `~/.config/ttt/plugins.ttt.json`).
- Logs: `/tmp/opencode/oc-bridge.log`, `/tmp/opencode/oc-sync.log`.
