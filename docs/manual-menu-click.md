# Manual verification: clicking a tree menu item

The keyboard path through the session tree menu is automated in
`test/menu_flow.sh`, as is the mouse path when the click is preceded by
a synthetic `hover` on the same cell (bare `click` synthesis does not
set the menu item's hover state in TTT 1.14.0, so it never activates).
Manual verification below remains the fallback for real-pointer users.

## Steps

1. Start TTT against a local OpenCode server and open the OpenCode sidebar.
2. Focus a session row with the pointer and press `Shift+Enter` (or
   click the row's `⋯`).
3. Click **Rename** with the pointer; type a new title and press Enter.
   Expected: `PATCH /api/session/<id> {"title":"…"}` and the sidebar reloads.
4. Repeat for **Archive** (expect `PATCH {"archived":true}`) and
   **Delete** (expect a confirm dialog, then `DELETE /api/session/<id>`).
5. Confirm the sidebar tree updates after each action.

Record the TTT version and the server URL you used. If any step does
nothing, capture a screenshot of the open menu and note the exact
coordinates clicked.
