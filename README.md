# OpenCode Chat (TTT plugin)

TTT sidebar plugin that manages OpenCode sessions/chats with a full CoT view and prompt composer.

## What it does

- Sidebar: session tree (root sessions + child/subagent sessions), status, open/new/refresh.
- Chat tab (per session): full message/part CoT (text, reasoning, tool calls with input/output/status/exit, file/patch/step/retry/compaction), subagent blocks collapsible (shows last action when collapsed).
- Prompt composer (below chat): prompt input (Enter sends), @ suggestions (skills/files/sessions), / command suggestions, provider/model dropdowns, reasoning variant when available, file attachment.
- Backed by OpenCode server API (`/session`, `/session/:id/message`, `/session/:id/prompt_async`, `/config/providers`, `/app/skills`, `/command`, `/find/file`).

## 0-click config

Reads env (TTT `system.env` permission):
- `OPENCODE_URL` / `OPENCODE_SERVER` (default `http://127.0.0.1:4096`, auto-tries `/api`)
- `OPENCODE_SERVER_USERNAME` (default `opencode`)
- `OPENCODE_SERVER_PASSWORD` (for basic auth)
- `OC_BRIDGE_URL` (default `http://127.0.0.1:4097`) for POST bridge

## POST bridge (TTT 1.14.0 runtime workaround)

In this TTT build `net.post` returned nil and `sys.exec` was not callable (sync net.get worked). POSTs (create session / send prompt) go through a tiny local bridge that forwards to OpenCode:

```sh
OPENCODE_URL=http://127.0.0.1:4096/api OPENCODE_SERVER_PASSWORD=<pass> node ~/.config/ttt/plugins/opencode-chat/oc-bridge.mjs
```

Reads use `net.get` directly against the OpenCode server.

## Install / load

Global: already at `~/.config/ttt/plugins/opencode-chat/` (this dir). Restart TTT or reload plugins; approve requested permissions.

Headless smoke:
```sh
TTT_CONFIG_DIR=/tmp/ttt-test OPENCODE_SERVER_PASSWORD=<pass> ttt --size 160x40 --plugin ~/.config/ttt/plugins/opencode-chat/init.lua README.md --exec "wait 1500; exec \"OpenCode Chat: Refresh\"; wait 1000; screenshot /tmp/oc.png; quit"
```

## Known limits

- TTT 1.14.0: `net.post` nil / `sys.exec` unavailable / `net.get_async` callback not observed in headless tests here; POST uses bridge. Re-test when TTT net/sys.exec behavior is confirmed.
- Tab-completion is handled in sidebar on_event; input widget may consume Tab (click suggestion / button as fallback).
- Auth uses built-in Lua base64 for Basic header.
