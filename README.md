# OpenCode Agent for TTT

An OpenCode copilot inside TTT: chat, editor actions, inline suggestions and terminal commands, rendered in TTT's own widget style.

## Features

- **Chat tab** per session: markdown conversation, tool calls, reasoning (toggle), busy badge, stop button.
- **Sidebar**: session tree with rename / archive / delete, new chat, refresh.
- **Composer**: `@file`, `@selection`, `@session`, `/commands`, model/agent selection, attachments.
- **Editor copilot actions**: explain, fix, improve, write tests, document, review (publishes diagnostics), commit message, generate a terminal command.
- **Inline suggestions**: opt-in ghost text at the cursor; `Tab` accepts, `Esc` dismisses.
- **Diff preview**: every code rewrite opens a preview with Accept / Reject / open Diff.
- **Settings dialog**: provider, model, agent, reasoning/tool display, inline suggestions.

All commands live under `Ctrl+K` chords (`Ctrl+K O` opens chat, `Ctrl+K ,` settings, etc.), matching TTT conventions.

## Install

```sh
curl -fsSL https://github.com/kubilaykadirx/ttt-opencode-agent/raw/main/install.sh | bash
```

Then start/reload TTT and Allow the permissions prompt.

## Requirements

- TTT 1.14+.
- A local OpenCode server. The plugin discovers it from `~/.local/state/opencode/service.json` (URL + password). Override with:

| Env | Meaning |
| --- | --- |
| `OPENCODE_URL` | Server base URL (default `http://127.0.0.1:4096`) |
| `OPENCODE_SERVER_USERNAME` / `OPENCODE_SERVER_PASSWORD` | Basic auth |
| `OPENCODE_SESSION` | Open this session id on startup |
| `OPENCODE_SERVICE_FILE` | Path to the server's `service.json` (default `~/.local/state/opencode/service.json`; must be under an approved `fs.read` path) |

### Reaching a non-local server

`network.http` is scoped to `127.0.0.1` and `localhost` by default. To reach a server elsewhere, widen the scope at install time:

```sh
./install.sh --hosts my-server.example.com
# or
OC_NET_HOSTS=my-server.example.com,10.0.0.5 ./install.sh
```

This rewrites `network.http` in `plugin.ttt.json`; TTT asks you to re-approve the plugin because the permission changed. You can also edit that list by hand and reload the plugin. Requests to an unlisted host fail with a permission error in the response table, which the plugin shows in its status line.

## Architecture

- `init.lua` is the whole plugin. It talks to the OpenCode HTTP API with `ttt.net.get_async` / `post_async`, so the TTT UI thread never blocks on a request. PATCH/DELETE go through `curl` because `ttt.net` exposes only GET/POST.
- Settings persist in `ttt.storage`; nothing is written into the plugin directory.
- No bridge or background syncer is required.

## Develop

```sh
./check.sh          # luac -p + mock server compile (+ luacheck/stylua if installed)
python3 test/mock_opencode.py 8797 /tmp/opencode/mock-requests.jsonl &
TTT_CONFIG_DIR=/tmp/ttt-test ttt --size 160x40 --plugin ./init.lua README.md \
  --exec "wait 1500; panel plugin.init; wait 500; screenshot /tmp/oc.png; quit"
```

The mock server records every request, so the send path can be tested without spending model tokens.

## Limits and verification status

Verified live against OpenCode 2.4.5: explain, fix (diff preview + Accept), document (diff preview), review (read-only findings). Write tests and ghost-text acceptance are proven deterministically by `test/tab_timer_harness.sh` and `test/ghost_flow.sh` against the mock server (live-model ghost completions were whitespace-only in testing, so live ghost quality remains model-dependent). The timeout is configurable (2/5/10 min) and a timed-out request now interrupts the server session.

Other limits:
- Responses are polled, not streamed token-by-token.
- The model picker lists providers from the server; the model id is a text field (the API has no model list endpoint).
- Rename/archive/delete are covered by `test/menu_flow.sh` through the plugin's registered commands against a mock server; the tree context-menu clicks are the same handlers but are not driven headlessly.
