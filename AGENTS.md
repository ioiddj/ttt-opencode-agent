# AGENTS.md — ttt-opencode-agent

OpenCode copilot plugin for TTT (chat, editor actions, inline suggestions, terminal).

## Commands
- `./check.sh` — `luac -p init.lua`, mock server compile, `test/mock_flow.sh` (+ luacheck/stylua if installed).
- Mock server: `python3 test/mock_opencode.py 8797 /tmp/opencode/mock-requests.jsonl`
- Mock flow: `./test/mock_flow.sh` (discovery, GET/POST, PATCH/DELETE)
- Sidebar smoke: `./test/sidebar_smoke.sh /tmp/opencode/sidebar.png`
- Smoke: `TTT_CONFIG_DIR=/tmp/ttt-test ttt --size 160x40 --plugin ./init.lua README.md --exec "wait 1500; panel plugin.init; wait 500; screenshot /tmp/oc.png; quit"`

## Carry-over work

`NOTES.md` records the open items — the internal identity rename to
`ttt-opencode-agent`, stale runtime files, and the remaining model-dependent risks.
Read it before starting non-trivial work in this plugin.

## Structure
- `init.lua` — the whole plugin: HTTP client, chat/sidebar/composer rendering, copilot actions, inline suggestions.
- `plugin.ttt.json` — manifest/permissions.
- `test/mock_opencode.py` — request-recording mock of the OpenCode API.
- `install.sh`, `launch-ttt.sh`, `README.md`, `RUNBOOK.md`.

## Rules
- Never block the TTT UI thread: use `net.get_async`/`net.post_async`; synchronous calls are only for explicit, bounded local work.
- Keep the plugin self-contained (no bridge/syncer).
- Server discovery: `OPENCODE_URL` first, then `~/.local/state/opencode/service.json`.
- Bound what you render: cap messages, parts and lines before building widgets.
- Sanitize untrusted model/tool text before rendering.

## Testing
- Run `./check.sh` before commit.
- Headless smoke + mock-server send test before pushing.
