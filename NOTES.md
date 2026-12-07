# NOTES.md — carry-over work for the next session

State as of 2026-12-07 (after PR #1 merged to master as `8b52d3d`, and the
identity rename landed as `1d45806`).

## 1. Internal identity rename — DONE

The repo, remote, install directory, TTT panel id (`plugin.ttt-opencode-agent`),
permission paths and `~/.config/ttt` config entries are all `ttt-opencode-agent`.
The last tracked `opencode-chat` identifiers (launcher comments/titles, AGENTS.md
carry-over sentence) were renamed in `1d45806`.

No compatibility shim was needed: no external consumer referenced the old name —
`~/.config/ttt/plugins.ttt.json` and `~/.config/ttt/state.json` were already
canonical, and the manifest `name` never changed, so no TTT re-approval was
triggered.

Two gitignored leftovers (`state.json`, `state.json.write.log`) still contain the
old string. They are runtime artifacts from the deleted bridge/syncer plugin, so
no code depends on them; delete them from your working tree when convenient.

Historical note for anyone reading old history: `git log` before `3ea39f7`
belongs to the pre-rename `opencode-chat` plugin and uses the old name in commit
subjects. Do not resurrect those paths.

## 2. Known-good facts (do not re-investigate)

- Remote: `ioiddj/ttt-opencode-agent`, default branch `master`, install path
  `https://raw.githubusercontent.com/ioiddj/ttt-opencode-agent/master/install.sh`
  (verified 200 after merge and again after the rename commit).
- `./check.sh` is green and is the release gate.
- Mouse activation in the tree menu needs `hover <cell>; click <cell>` — a bare
  synthetic click never sets hover state. Coordinates are derived at runtime by
  `test/derive_coords.py`, not hardcoded.
- Tests stub the model via `OC_STUB_COMPLETION` (or an explicitly configured
  `OC_STUB_COMPLETION_FILE`); the unconditional file fallback was removed so a
  stale file cannot force suggestions.

## 3. Open risks

- Live-model ghost completions returned whitespace-only in testing; only the
  stubbed accept path is proven end to end.
- Copilot actions are polled, not streamed.
- `network.http` is scoped to `127.0.0.1`/`localhost`; widen via
  `install.sh --hosts …` for a remote server.