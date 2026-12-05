# AGENTS.md — opencode-chat

TTT sidebar plugin for managing OpenCode sessions/chats from inside TTT.

## Commands
- `./check.sh` — `luac -p init.lua` + `node --check` (+ optional luacheck/stylua if installed)
- Bridge: `node oc-bridge.mjs` (serves `/state`, `/proxy`; default port 4097)
- Syncer: `node oc-sync.mjs` (polls OpenCode, writes compact `state.json`, drains `req.json`)
- Smoke: `TTT_CONFIG_DIR=/tmp/ttt-test ttt --size 160x40 --plugin ./init.lua README.md --exec "wait 1500; panel plugin.opencode-chat; wait 500; screenshot /tmp/oc.png; quit"`

## Structure
- `init.lua` — TTT plugin (sidebar/chat tabs/composer). No blocking work on automatic init/poll/render/typing paths.
- `oc-bridge.mjs` — localhost bridge for state read + POST proxy (TTT 1.14.0 net/fs workaround).
- `oc-sync.mjs` — poller that writes capped/compact state + drains queued requests.
- `plugin.ttt.json` — TTT manifest/permissions.
- `install.sh`, `README.md`, `RUNBOOK.md` — user install/docs.

## Rules
- Never block the TTT UI thread: automatic paths must be cache/throttle only; HTTP only on explicit Refresh/Send/New.
- Keep `state.json` ≤ 2MB (staged trimming in syncer tests).
- Request dedupe: stable IDs (`id`), queue -> inflight -> done; no unsafe deletion of `req.json`.
- Singleton: only one `oc-sync.mjs` at a time (lock `state.json.lock`).

## Env
`OPENCODE_URL` / `OPENCODE_SERVER`, `OPENCODE_SERVER_USERNAME`, `OPENCODE_SERVER_PASSWORD`, `OC_BRIDGE_URL`, `OC_STATE_FILE`, `OC_REQ_FILE`, `OC_POLL_MS`.

## Testing
- Run `./check.sh` before commit.
- Headless smoke + manual click-test in TTT before pushing (perms prompt must Allow cleanly).
