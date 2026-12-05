# OpenCode Chat (TTT plugin)

Manage OpenCode sessions from inside TTT: sidebar session tree, per-session chat tab with full CoT/tool traces, and prompt composer — backed by your local OpenCode server.

## Install (one move)

```sh
curl -fsSL https://github.com/kubilaykadirx/opencode-chat/raw/main/install.sh | bash
```

The installer clones/copies the plugin to `~/.config/ttt/plugins/opencode-chat`, installs nothing extra (Node only), starts `oc-bridge.mjs` + `oc-sync.mjs` in the background (logs in `/tmp/opencode/`), and prints next steps. Re-running is safe (idempotent).

Options:

```sh
curl -fsSL https://github.com/kubilaykadirx/opencode-chat/raw/main/install.sh | bash -s -- --no-start
curl -fsSL https://github.com/kubilaykadirx/opencode-chat/raw/main/install.sh | bash -s -- --dir "$HOME/.config/ttt/plugins/opencode-chat"
```

Env the installer respects: `OPENCODE_URL` (default `http://127.0.0.1:4096`), `OPENCODE_SERVER_PASSWORD`, `OPENCODE_SERVER_USERNAME` (default `opencode`), `OC_BRIDGE_URL` (default `http://127.0.0.1:4097`).

## Manual install (if you prefer)

1. Ensure OpenCode server is running (default `http://127.0.0.1:4096`).
2. Copy/clone this repo to `~/.config/ttt/plugins/opencode-chat/`.
3. Start bridge + syncer:
   ```sh
   cd ~/.config/ttt/plugins/opencode-chat
   OPENCODE_URL=http://127.0.0.1:4096/api OPENCODE_SERVER_PASSWORD='<pass>' node oc-bridge.mjs > /tmp/oc-bridge.log 2>&1 &
   OPENCODE_URL=http://127.0.0.1:4096/api OPENCODE_SERVER_PASSWORD='<pass>' node oc-sync.mjs > /tmp/oc-sync.log 2>&1 &
   ```
4. Start/reload TTT and **Allow** the plugin permissions prompt.

## Use

- Sidebar `OpenCode`: session tree (roots + subagents), status, New/Refresh.
- Chat tab per session: messages/parts (text, reasoning, tool calls, file/patch/step/retry/compaction), collapsible tools/subagents.
- Composer: Enter sends, `@` suggests skills/files/sessions, `/` suggests commands, provider/model dropdowns, reasoning variant when present, attachments.
- Keys: `ctrl+k o` open active tab, `ctrl+k n` new, `ctrl+k s` send.

## Develop

```sh
git clone https://github.com/kubilaykadirx/opencode-chat.git
cd opencode-chat
./check.sh
node oc-bridge.mjs > /tmp/oc-bridge.log 2>&1 &
node oc-sync.mjs > /tmp/oc-sync.log 2>&1 &
TTT_CONFIG_DIR=/tmp/ttt-test ttt --size 160x40 --plugin ./init.lua README.md \
  --exec "wait 1500; panel plugin.opencode-chat; wait 500; screenshot /tmp/oc.png; quit"
```

Live click-test: `ttt` in a terminal, approve permissions, open `OpenCode` sidebar, Refresh, open a session, send a prompt.

## Troubleshooting

- `state too large` / empty sessions → stale `oc-sync.mjs` running old code; kill duplicates, keep one syncer (lock at `state.json.lock`), state is capped at 2MB.
- `filesystem API not available` / net nil → expected on TTT 1.14.0; right path is bridge `/state` + `/proxy` (see `RUNBOOK.md`).
- Send/New queued but no effect → bridge or syncer not running; check `/tmp/oc-bridge.log` and `/tmp/oc-sync.log`.
