# NOTES.md — carry-over work for the next session

State as of 2026-12-07 (after PR #1 merged to master as `8b52d3d`).
Everything below was **not** done and needs a decision or work next session.

## 1. Internal identity rename: `opencode-chat` → `ttt-opencode-agent` — DONE

**DONE 2026-12-07 (working tree, uncommitted):** manifest `name`, install.sh DIR
defaults, launcher comments/titles, AGENTS.md header and README naming were already
`ttt-opencode-agent` on master; the last tracked hit was the AGENTS.md carry-over
sentence (now reworded). Only gitignored `state.json` / `state.json.write.log`
leftovers still contain the old string (1 hit each) — stale-but-ignored, no action.

The repo, remote and installed directory are all `ttt-opencode-agent`, but
internal identity strings still say `opencode-chat`:

- `launch-ttt-gnome.sh` / `launch-ttt-xterm.sh`: comments and window titles
  ("TTT click-test: opencode-chat").
- `README.md` / `AGENTS.md`: the AGENTS.md title header still reads
  `# AGENTS.md — opencode-chat`.
- History: the local git history (`5d1c10f`, `04e19a2`, `d70989d`) predates the
  rename and keeps the old plugin name in commit subjects.
- `state.json` / `state.json.write.log` are stale runtime leftovers from the old
  bridge/syncer plugin; they are gitignored but live in the working tree.

Why this was **not** done: the plugin manifest `name` must match the install
directory name, TTT panel ids are `plugin.<manifest-name>`, and user config
references those ids. Renaming is a functional change (dialogs, re-approval,
sidebar order in `~/.config/ttt/state.json`), not a drive-by edit.

What to do next session (in this order):

1. Decide the canonical id. Recommended: keep `ttt-opencode-agent`, since the
   merged repo and install path already use it.
2. If the rename is approved: change manifest `name`, update every
   `fs.read`/`fs.write` path and the `plugin.<name>` references, approve the new
   manifest in TTT, repoint `~/.config/ttt/plugins.ttt.json` + `state.json`
   sidebar order, then rerun `./check.sh`.
3. Fix the cosmetic-only ones regardless (launcher comments/titles, AGENTS.md
   header, README naming) — these are safe and independent of step 2.
4. Delete the stale `state.json` / `state.json.write.log` from the working
   tree (they are gitignored, so nothing else to do).

## 2. Known-good facts (do not re-investigate)

- Remote: `ioiddj/ttt-opencode-agent`, default branch `master`, install path
  `https://raw.githubusercontent.com/ioiddj/ttt-opencode-agent/master/install.sh`
  (verified 200 after merge).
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