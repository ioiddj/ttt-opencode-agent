-- ttt-opencode-agent
-- OpenCode copilot for TTT: chat, editor actions, inline suggestions, terminal.
-- Direct async HTTP to the OpenCode server (no external bridge required).

local ttt = require("ttt")
local json = require("ttt.json")
local net = require("ttt.net")
local fs = require("ttt.fs")
local sys = require("ttt.system")
local editor = require("ttt.editor")
local deco = require("ttt.decorations")
local events = require("ttt.events")
local storage = require("ttt.storage")
local diag = require("ttt.diagnostics")
local term = require("ttt.terminal")

local function env(name, default)
  local v = sys.env(name)
  if v == nil or v == "" then return default end
  return v
end

local AUTH_USER = "opencode"
local DIR = ttt.plugin_dir() or "."
local STATE_DIR = (env("HOME", "/home/user")) .. "/.local/state/opencode"

-- Discover the local OpenCode server when no explicit URL is configured.
local function discover()
  local url = env("OPENCODE_URL", env("OPENCODE_SERVER", ""))
  local pass = env("OPENCODE_SERVER_PASSWORD", "")
  local user = env("OPENCODE_SERVER_USERNAME", "opencode")
  if url == "" or pass == "" then
    local svc_path = env("OPENCODE_SERVICE_FILE", STATE_DIR .. "/service.json")
    local ok, raw = pcall(fs.read, svc_path)
    if ok and type(raw) == "string" and raw ~= "" then
      local okj, svc = pcall(json.decode, raw)
      if okj and type(svc) == "table" then
        if url == "" and svc.url then url = svc.url end
        if pass == "" and svc.password then pass = svc.password end
      end
    end
  end
  if url == "" then url = "http://127.0.0.1:4096" end
  url = url:gsub("/+$", "")
  if not url:match("/api$") then url = url .. "/api" end
  return url, pass, user
end

local BASE, PASS = "", ""

local function enc(s)
  return (tostring(s):gsub("([^%w%-%._~])", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function short(s, n)
  s = tostring(s or ""):gsub("\n", " ")
  if #s <= n then return s end
  return s:sub(1, n - 1) .. "…"
end

local function log(msg) ttt.log("info", "[opencode] " .. tostring(msg)) end
local function logerr(msg) ttt.log("error", "[opencode] " .. tostring(msg)) end

local function auth_headers(extra)
  local h = extra or {}
  h["Accept"] = h["Accept"] or "application/json"
  if PASS ~= "" then
    local raw = AUTH_USER .. ":" .. PASS
    local b = (crypto and crypto.base64_encode) and crypto.base64_encode(raw) or raw
    h["Authorization"] = "Basic " .. b
  end
  return h
end

-- =============================================================================
-- STATE
-- =============================================================================

local function sget(key, default)
  local v = storage.get("opencode." .. key)
  if v == nil then return default end
  return v
end
local function sset(key, value) storage.set("opencode." .. key, value) end

local state = {
  sessions = {},
  active = nil,
  messages = {},
  providers = {},
  agents = {},
  skills = {},
  commands = {},
  busy = {},
  connected = false,
  last_error = nil,
  composer = sget("composer", ""),
  providerID = sget("providerID", ""),
  modelID = sget("modelID", ""),
  variant = sget("variant", "default"),
  agent = sget("agent", ""),
  attach = {},
  suggestions = {},
  sug_kind = "",
  expanded = {},
  tabs = {},
  chat_panels = {},
  sidebar_panel = nil,
  copilot_session = sget("copilot_session", ""),
  ghost = nil,
  gen = { sessions = 0, messages = 0, providers = 0, agents = 0, skills = 0, commands = 0 },
  poll_ticks = 0,
  poll_until = {},
  pending = {},
  asks = {},
  action_busy = false,
  action_label = nil,
  settings = {
    auto_suggest = sget("auto_suggest", false),
    suggest_delay = sget("suggest_delay", 900),
    timeout_ms = sget("timeout_ms", 300000),
    context_lines = sget("context_lines", 60),
    show_reasoning = sget("show_reasoning", false),
    show_tools = sget("show_tools", true),
    chat_limit = sget("chat_limit", 20),
  },
}

local function defer(fn) table.insert(state.pending, fn) end

local function toast(msg, level)
  ttt.notify(tostring(msg), level or "info")
end

local function set_status()
  local label = state.action_label or (state.connected and "OC" or "OC offline")
  if state.active and state.busy[state.active] then label = label .. " •" end
  pcall(ttt.set_status_item, "right", "opencode", label)
end

-- =============================================================================
-- HTTP (async, generation-guarded)
-- =============================================================================

local function redraw_all()
  if state.sidebar_panel then pcall(function() state.sidebar_panel:redraw() end) end
  if state.bottom_panel then pcall(function() state.bottom_panel:redraw() end) end
  local cp = state.active and state.chat_panels[state.active]
  if cp then pcall(function() cp:redraw() end) end
end

local function on_response(resp, cb)
  if type(resp) ~= "table" then cb(nil, "no response") return end
  if resp.status == 0 or resp.error then
    state.connected = false
    state.last_error = tostring(resp.error or "network error")
    logerr("net: " .. state.last_error)
    cb(nil, state.last_error)
    return
  end
  state.connected = true
  state.last_error = nil
  local body = resp.body
  local data = nil
  if body and body ~= "" then
    local okd, v = pcall(json.decode, body)
    if okd then data = v end
  end
  if resp.status >= 400 then
    local msg = "HTTP " .. tostring(resp.status)
    if type(data) == "table" then msg = msg .. ": " .. short(data.error or data.message or body, 160) end
    cb(nil, msg, data)
    return
  end
  if type(data) == "table" and data.data ~= nil then data = data.data end
  cb(data, nil)
end

-- net only exposes GET/POST; PATCH/DELETE go through curl (declared in system.exec).
local function curl_api(method, path, body, cb)
  local args = { "-sS", "-X", method, "-u", AUTH_USER .. ":" .. PASS,
    "-H", "Accept: application/json", "-w", "\n%{http_code}" }
  if body ~= nil then
    table.insert(args, "-H"); table.insert(args, "Content-Type: application/json")
    table.insert(args, "--data-binary"); table.insert(args, json.encode(body))
  end
  table.insert(args, BASE .. path)
  sys.exec_async("curl", args, function(res)
    local out = (res and res.stdout) or ""
    local code = tonumber(out:match("(%d+)%s*$")) or 0
    local payload = out:gsub("\n?%d+%s*$", "")
    on_response({ status = code, body = payload }, cb)
  end)
end

local function api(method, path, body, cb)
  cb = cb or function() end
  local url = BASE .. path
  local opts = { headers = auth_headers({ ["Content-Type"] = "application/json" }) }
  if method == "GET" then
    net.get_async(url, { headers = opts.headers }, function(resp) on_response(resp, cb) end)
  elseif method == "POST" then
    opts.body = json.encode(body or {})
    net.post_async(url, opts, function(resp) on_response(resp, cb) end)
  else
    curl_api(method, path, body, cb)
  end
end

-- =============================================================================
-- DATA LOADERS
-- =============================================================================

local function sort_sessions()
  table.sort(state.sessions, function(a, b)
    return ((a.time and a.time.updated) or 0) > ((b.time and b.time.updated) or 0)
  end)
end

local function refresh_sessions()
  state.gen.sessions = state.gen.sessions + 1
  local gen = state.gen.sessions
  api("GET", "/session?limit=100", nil, function(data, err)
    if gen ~= state.gen.sessions then return end
    if err then state.last_error = err; redraw_all(); return end
    if type(data) == "table" then
      state.sessions = {}
      for _, s in ipairs(data) do
        if type(s) == "table" and not (s.time and s.time.archived) then table.insert(state.sessions, s) end
      end
      sort_sessions()
    end
    redraw_all(); set_status()
  end)
end

local function refresh_providers()
  state.gen.providers = state.gen.providers + 1
  local gen = state.gen.providers
  api("GET", "/provider", nil, function(data, err)
    if gen ~= state.gen.providers then return end
    if not err and type(data) == "table" then state.providers = data end
    redraw_all()
  end)
end

local function refresh_agents()
  state.gen.agents = state.gen.agents + 1
  local gen = state.gen.agents
  api("GET", "/agent", nil, function(data, err)
    if gen ~= state.gen.agents then return end
    if not err and type(data) == "table" then state.agents = data end
    redraw_all()
  end)
end

local function refresh_skills()
  state.gen.skills = state.gen.skills + 1
  local gen = state.gen.skills
  api("GET", "/skill", nil, function(data, err)
    if gen ~= state.gen.skills then return end
    if not err and type(data) == "table" then state.skills = data end
    redraw_all()
  end)
end

local function refresh_commands()
  state.gen.commands = state.gen.commands + 1
  local gen = state.gen.commands
  api("GET", "/command", nil, function(data, err)
    if gen ~= state.gen.commands then return end
    if not err and type(data) == "table" then state.commands = data end
    redraw_all()
  end)
end

local function refresh_all()
  refresh_sessions(); refresh_providers(); refresh_agents(); refresh_skills(); refresh_commands()
end

-- =============================================================================
-- SESSIONS / MESSAGES
-- =============================================================================

local function session_by_id(id)
  for _, s in ipairs(state.sessions) do if s.id == id then return s end end
  return nil
end

local function session_busy(id)
  local s = session_by_id(id)
  if not s or not s.time then return state.busy[id] == true end
  if s.archived or s.time.archived then return false end
  local busy, idle, updated = s.time.busy or 0, s.time.idle or 0, s.time.updated or 0
  if updated > 0 and updated < 1e12 then updated = updated * 1000 end
  if busy <= idle then return false end
  if updated == 0 then return state.busy[id] == true end
  local age = os.time() * 1000 - updated
  if age < 0 then age = -age end
  -- Old sessions keep busy > idle forever; only recent activity counts as running.
  return age < 10 * 60 * 1000 or (state.poll_until[id] or 0) > os.time()
end

local function message_text(msg)
  local out = {}
  local content = msg.content or msg.parts or {}
  for _, p in ipairs(content) do
    if type(p) == "table" and p.type == "text" and type(p.text) == "string" then table.insert(out, p.text) end
  end
  return table.concat(out, "\n")
end

local function refresh_messages(id, cb)
  if not id then return end
  state.gen.messages = state.gen.messages + 1
  local gen = state.gen.messages
  api("GET", "/session/" .. enc(id) .. "/message?limit=100", nil, function(data, err)
    if gen ~= state.gen.messages then return end
    if err then state.last_error = err; redraw_all(); return end
    if type(data) == "table" then
      state.messages[id] = data
      local s = session_by_id(id)
      state.busy[id] = s and session_busy(id) or false
    end
    redraw_all()
    if cb then cb() end
  end)
end

local function ensure_chat_tab(id)
  if state.tabs[id] then return end
  state.tabs[id] = true
  local s = session_by_id(id)
  local title = (s and s.title) or ("Chat " .. tostring(id):sub(1, 8))
  ttt.open_tab({
    id = "ocagent:" .. id,
    title = "Chat: " .. short(title, 24),
    render = function(panel)
      state.chat_panels[id] = panel
      render_chat(panel, id)
    end,
    on_close = function()
      state.tabs[id] = nil
      state.chat_panels[id] = nil
    end,
  })
  pcall(ttt.focus_tab, "ocagent:" .. id)
end

local function open_session(id)
  if not id then return end
  state.active = id
  -- open_tab from a panel/menu callback is dropped; the main interval drains this.
  defer(function() ensure_chat_tab(id) end)
  refresh_messages(id)
  redraw_all()
end

local function create_session(cb)
  api("POST", "/session", { title = "TTT chat" }, function(data, err)
    if err then toast("New chat failed: " .. err, "error"); return end
    if type(data) == "table" and data.id then
      refresh_sessions()
      open_session(data.id)
      if cb then cb(data.id) end
    end
  end)
end

local function patch_session(id, body)
  api("PATCH", "/session/" .. enc(id), body, function(_, err)
    if err then toast("Update failed: " .. err, "error") else refresh_sessions() end
  end)
end

local function delete_session(id)
  ttt.confirm("Delete this session?", function()
    api("DELETE", "/session/" .. enc(id), nil, function(_, err)
      if err then toast("Delete failed: " .. err, "error"); return end
      state.tabs[id] = nil; state.chat_panels[id] = nil
      if state.active == id then state.active = nil end
      refresh_sessions()
    end)
  end)
end

-- =============================================================================
-- COPILOT ACTIONS (ask the model, then act on the editor)
-- =============================================================================

local function find_copilot_session(cb)
  local want = "TTT Copilot"
  if state.copilot_session ~= "" then
    for _, s in ipairs(state.sessions) do
      if s.id == state.copilot_session then cb(s.id); return end
    end
  end
  for _, s in ipairs(state.sessions) do
    if s.title == want then
      state.copilot_session = s.id; sset("copilot_session", s.id); cb(s.id); return
    end
  end
  api("POST", "/session", { title = want }, function(data, err)
    if err or type(data) ~= "table" or not data.id then
      toast("Could not create copilot session", "error"); cb(nil); return
    end
    state.copilot_session = data.id
    sset("copilot_session", data.id)
    refresh_sessions()
    cb(data.id)
  end)
end

local function last_assistant_text(msgs, since)
  for i = #msgs, 1, -1 do
    local m = msgs[i]
    if type(m) == "table" and m.type == "assistant" then
      local t = m.time or {}
      if (t.completed or 0) >= since then
        local txt = message_text(m)
        if txt ~= "" then return txt end
      end
    end
  end
  return nil
end

local function ask(prompt, on_done, label)
  if state.action_busy then toast("Copilot is busy", "warning"); return end
  state.action_busy = true
  state.action_label = label or "OC …"
  state.action_gen = (state.action_gen or 0) + 1
  local gen = state.action_gen
  local function finish()
    if gen ~= state.action_gen then return false end
    state.action_busy = false
    state.action_label = nil
    set_status()
    return true
  end
  set_status()
  find_copilot_session(function(sid)
    if not sid or gen ~= state.action_gen then finish(); return end
    local model = state.modelID ~= "" and state.modelID or nil
    if model and state.providerID ~= "" then
      api("POST", "/session/" .. enc(sid) .. "/model", { model = { id = model, providerID = state.providerID, variant = state.variant } }, function() end)
    end
    api("POST", "/session/" .. enc(sid) .. "/prompt", { text = prompt }, function(_, err)
      if gen ~= state.action_gen then return end
      if err then
        if finish() then toast("Copilot request failed: " .. err, "error") end
        return
      end
      local any = false
      for _, s in ipairs(state.sessions) do if s.id == sid then any = true; break end end
      if not any then refresh_sessions() end
      table.insert(state.asks, { sid = sid, started = os.time() * 1000, on_done = on_done, finish = finish, gen = gen, tries = 0, busy = false })
    end)
  end)
end

local function remove_ask(a)
  for i = #state.asks, 1, -1 do
    if state.asks[i] == a then table.remove(state.asks, i) end
  end
end

-- Driven by the main interval: nested ttt.set_interval callbacks are unreliable here.
local function poll_asks()
  for i = #state.asks, 1, -1 do
    local a = state.asks[i]
    if a.gen ~= state.action_gen then
      remove_ask(a)
    elseif not a.busy then
      a.busy = true
      a.tries = a.tries + 1
      api("GET", "/session/" .. enc(a.sid) .. "/message?limit=50", nil, function(msgs, merr)
        a.busy = false
        if a.gen ~= state.action_gen then remove_ask(a); return end
        local txt = (not merr and type(msgs) == "table") and last_assistant_text(msgs, a.started) or nil
        if txt then
          remove_ask(a)
          if a.finish() then a.on_done(txt) end
        elseif merr or a.tries > math.floor((tonumber(state.settings.timeout_ms) or 300000) / 1000) then
          remove_ask(a)
          api("POST", "/session/" .. enc(a.sid) .. "/interrupt", {}, function(_, ierr)
            if ierr then logerr("interrupt failed: " .. ierr) end
          end)
          if a.finish() then
            state.last_error = merr and ("Copilot failed: " .. merr) or "Copilot timed out"
            toast(state.last_error, "error")
          end
        end
      end)
    end
  end
end

local function strip_fence(s)
  s = tostring(s or "")
  local body = s:match("^%s*```[%w%+%-_%.]*\n(.-)\n?```%s*$")
  body = body or s
  -- Models sometimes echo prompt wrapper tags around the payload.
  body = body:gsub("^%s*<[%w_%-]+[^>]*>%s*", "")
  body = body:gsub("%s*</[%w_%-]+>%s*$", "")
  return body
end

local function usable_completion(txt)
  local body = strip_fence(txt)
  local first = body:match("^[^\n]*") or ""
  if first:match("^%s*$") then return nil end
  return body, first
end

local function context_block(include_file)
  local path = editor.file_path()
  local lines = {}
  local sel = editor.selection()
  if sel and sel.active then
    local text = editor.selection_text()
    table.insert(lines, "Selected text from " .. tostring(path) .. " (" .. sel.start_line .. ":" .. sel.start_col .. "-" .. sel.end_line .. ":" .. sel.end_col .. "):")
    table.insert(lines, "```")
    table.insert(lines, text)
    table.insert(lines, "```")
  elseif include_file and path and path ~= "" then
    local buf = editor.buffer_lines()
    local n = state.settings.context_lines
    local cur = editor.cursor().line
    local from = math.max(1, cur - math.floor(n / 2))
    local to = math.min(#buf, from + n - 1)
    table.insert(lines, "File " .. path .. " (lines " .. from .. "-" .. to .. "):")
    table.insert(lines, "```")
    for i = from, to do table.insert(lines, (i == cur and ">> " or "   ") .. i .. ": " .. buf[i]) end
    table.insert(lines, "```")
  end
  return table.concat(lines, "\n")
end

local function ask_with_context(instruction, include_file, on_done)
  local ctx = context_block(include_file)
  local prompt = instruction
  if ctx ~= "" then prompt = instruction .. "\n\n" .. ctx end
  ask(prompt, on_done)
end

local function proposal_lines(s)
  local t = {}
  for line in (tostring(s or "") .. "\n"):gmatch("(.-)\n") do
    t[#t + 1] = (line:gsub("\r$", ""))
  end
  if #t > 0 and t[#t] == "" then t[#t] = nil end
  return t
end

local function preview_and_apply(title, proposal)
  local sel = editor.selection()
  local path = editor.file_path()
  local buf = editor.buffer_lines()
  local prop = proposal_lines(proposal)
  local text = table.concat(prop, "\n")
  if #prop == 0 then toast("Nothing to apply", "warning"); return end
  local old = {}
  local whole = false
  if sel and sel.active then
    for i = sel.start_line, sel.end_line do table.insert(old, editor.get_line(i) or "") end
  else
    whole = #buf > 0 and #prop >= #buf and (prop[1] == buf[1] or #prop > #buf)
    old = whole and buf or { editor.current_line() or "" }
  end
  local function end_col(line)
    local line_text = editor.get_line(line) or ""
    if editor.byte_to_col then return editor.byte_to_col(line_text, #line_text + 1) end
    return #line_text + 1
  end
  ttt.open_dialog({
    title = title,
    width = 100,
    height = 30,
    render = function(panel)
      panel:markdown({ text = "```diff\n" .. (function()
        local out = {}
        for _, l in ipairs(old) do table.insert(out, "- " .. l) end
        for _, l in ipairs(prop) do table.insert(out, "+ " .. l) end
        return table.concat(out, "\n")
      end)() .. "\n```" })
      panel:hstack({ gap = 1, render = function(p)
        p:button({ label = "&Accept", style = "filled", on_click = function()
          ttt.close_dialog()
          if not path then toast("No file to apply to", "error"); return end
          editor.begin_undo_group()
          if sel and sel.active then
            editor.replace(sel.start_line, sel.start_col, sel.end_line, sel.end_col, text)
          elseif #buf == 0 then
            editor.replace(1, 1, 1, 1, text)
          elseif whole then
            editor.replace(1, 1, #buf, end_col(#buf), text)
          else
            local c = editor.cursor()
            editor.replace(c.line, 1, c.line, end_col(c.line), text)
          end
          editor.end_undo_group()
          toast("Applied", "success")
        end })
        p:button({ label = "&Reject", on_click = function() ttt.close_dialog() end })
        p:button({ label = "&Diff", on_click = function()
          ttt.close_dialog()
          ttt.open_diff(title, old, prop, path)
        end })
      end })
    end,
  })
end

local copilot_actions = {}

copilot_actions.explain = function()
  ask_with_context("Explain the selected code (or the file around the cursor) clearly and concisely. Do not rewrite it.", true, function(txt)
    ttt.open_readonly("Explain", (function()
      local out = {}
      for line in (txt .. "\n"):gmatch("(.-)\n") do table.insert(out, line) end
      return out
    end)())
  end)
end

copilot_actions.fix = function()
  ask_with_context("Fix the selected code (or the code at the cursor). Return ONLY the replacement code, no fences, no explanation.", true, function(txt)
    preview_and_apply("Fix", strip_fence(txt))
  end)
end

copilot_actions.improve = function()
  ask_with_context("Improve the selected code for clarity, correctness and edge cases. Return ONLY the replacement code, no fences, no explanation.", true, function(txt)
    preview_and_apply("Improve", strip_fence(txt))
  end)
end

copilot_actions.tests = function()
  ask_with_context("Write tests for the selected code (or the file around the cursor). Return only test code.", true, function(txt)
    local lines = {}
    -- string.gmatch iterators crash inside this async ask callback on the TTT
    -- Lua runtime, so split with find/sub, which are stable here.
    local s = strip_fence(txt)
    local pos = 1
    while true do
      local nl = s:find("\n", pos, true)
      if not nl then lines[#lines + 1] = s:sub(pos); break end
      lines[#lines + 1] = s:sub(pos, nl - 1)
      pos = nl + 1
    end
    -- Queue the output for the main loop: the ask callback must stay minimal,
    -- and the panel redraw is owned by the interval that drains state.pending.
    defer(function()
      local id = state.active
      if id and state.chat_panels[id] then
        local msgs = state.messages[id] or {}
        msgs[#msgs + 1] = { type = "assistant", content = { { type = "text", text = "```lua\n" .. table.concat(lines, "\n") .. "\n```" } } }
        state.messages[id] = msgs
        state.chat_panels[id]:redraw()
      else
        state.tests_lines = lines
        ttt.show_panel("bottom")
        if state.bottom_panel then state.bottom_panel:redraw() end
      end
    end)
  end)
end

copilot_actions.doc = function()
  ask_with_context("Add documentation comments to the selected code (or the function at the cursor). Return ONLY the replacement code, no fences.", true, function(txt)
    preview_and_apply("Document", strip_fence(txt))
  end)
end

copilot_actions.review = function()
  ask_with_context("Review the file for bugs, security issues and unclear code. Reply as a short markdown list, each item starting with `LINE <n>: <severity>: <problem>`.", true, function(txt)
    local path = editor.file_path()
    local items = {}
    for line, sev, msg in txt:gmatch("[Ll][Ii][Nn][Ee]%s+(%d+)%s*:%s*([%w _%-]+)%s*:%s*(.+)") do
      local n = tonumber(line)
      if n then
        table.insert(items, { line = n, col = 1, end_line = n, end_col = 2, severity = (sev:lower():find("error") and "error") or (sev:lower():find("warn") and "warning") or "info", message = msg })
      end
    end
    if path and #items > 0 then
      diag.publish(path, items)
      toast("Published " .. #items .. " findings", "success")
    end
    ttt.open_readonly("Review", (function()
      local out = {}
      for line in (txt .. "\n"):gmatch("(.-)\n") do table.insert(out, line) end
      return out
    end)())
  end)
end

copilot_actions.commit = function()
  sys.exec_async("git", { "diff", "--staged" }, function(res)
    local diff = (res and res.stdout) or ""
    if diff == "" then
      sys.exec_async("git", { "diff" }, function(res2)
        local d2 = (res2 and res2.stdout) or ""
        if d2 == "" then toast("No changes to describe", "warning"); return end
        ask("Write a conventional commit message for this diff. Reply with the message only.\n\n" .. d2, function(txt)
          ttt.open_readonly("Commit message", { strip_fence(txt) })
        end)
      end)
      return
    end
    ask("Write a conventional commit message for this diff. Reply with the message only.\n\n" .. diff, function(txt)
      ttt.open_readonly("Commit message", { strip_fence(txt) })
    end)
  end)
end

copilot_actions.terminal = function()
  ttt.open_dialog({
    title = "Describe a command",
    render = function(panel)
      panel:input({ placeholder = "e.g. list the largest files here", autofocus = true, on_submit = function(text)
        ttt.close_dialog()
        if not text or text == "" then return end
        ask("Write a single shell command for this request: " .. text .. "\nReply with the command only, no explanation, no fences.", function(cmd)
          cmd = strip_fence(cmd):gsub("^%s+", ""):gsub("%s+$", "")
          ttt.open_dialog({
            title = "Run command?",
            render = function(p)
              p:markdown("```sh\n" .. cmd .. "\n```")
              p:hstack({ gap = 1, render = function(row)
                row:button({ label = "&Run", style = "filled", on_click = function()
                  ttt.close_dialog()
                  local id = term.spawn and term.spawn({ shell = "", label = "sh" })
                  if id then term.send(id, cmd .. "\n"); term.focus(id)
                  else toast("Terminal unavailable", "warning") end
                end })
                row:button({ label = "&Copy", on_click = function()
                  ttt.clipboard_write(cmd); ttt.close_dialog(); toast("Copied", "success")
                end })
                row:button({ label = "&Cancel", on_click = function() ttt.close_dialog() end })
              end })
            end,
          })
        end)
      end })
    end,
  })
end

-- =============================================================================
-- INLINE SUGGESTIONS (ghost text)
-- =============================================================================

local function clear_ghost()
  local g = state.ghost
  state.ghost = nil
  if g and g.path then pcall(deco.clear, g.path) end
end

local function request_suggestion()
  local stub = env("OC_STUB_COMPLETION", "")
  local stub_file = env("OC_STUB_COMPLETION_FILE", "")
  if stub == "" and stub_file ~= "" then
    local ok, raw = pcall(fs.read, stub_file)
    if ok and type(raw) == "string" then stub = raw:gsub("\n$", "") end
  end
  local forced = state.force_suggest or stub ~= ""
  if state.action_busy or (not state.settings.auto_suggest and not forced) then return end
  local path = editor.file_path()
  if not path or path == "" then return end
  local cur = editor.cursor()
  local buf = editor.buffer_lines()
  local from = math.max(1, cur.line - 30)
  local to = math.min(#buf, cur.line + 10)
  local before, after = {}, {}
  for i = from, cur.line do
    local l = buf[i] or ""
    if i == cur.line then l = l:sub(1, math.max(0, cur.col - 1)) end
    table.insert(before, l)
  end
  local line = buf[cur.line] or ""
  table.insert(after, line:sub(cur.col))
  for i = cur.line + 1, to do table.insert(after, buf[i] or "") end
  local prompt = "You are an inline code completion engine. Continue the code exactly at <CURSOR>. "
    .. "Output only the continuation text, no backticks, no explanation, no repeated context. "
    .. "If the line is already complete, continue on the next line with the next logical statement.\n```\n"
    .. table.concat(before, "\n") .. "<CURSOR>" .. table.concat(after, "\n") .. "\n```"
  local want_path, want_line, want_col = path, cur.line, cur.col
  local function on_completion(txt)
    local body, first = usable_completion(txt)
    if not body then return end
    local c = editor.cursor()
    if editor.file_path() ~= want_path or c.line ~= want_line or c.col ~= want_col then return end
    state.ghost = { path = want_path, line = want_line, col = want_col, text = body }
    pcall(deco.set, want_path, { { line = want_line, col = want_col, ghost_text = first } })
    ttt.notify("Suggestion ready — Tab to accept", "info")
  end
  -- Deterministic test hook: no model call when OC_STUB_COMPLETION is set.
  if stub ~= "" then on_completion(stub); return end
  ask(prompt, on_completion, "OC suggest")
end

local function accept_ghost()
  local g = state.ghost
  if not g then return false end
  local c = editor.cursor()
  -- Ghost text is only valid where it was rendered; a moved cursor or a file switch would paste it in the wrong place.
  if not g.path or editor.file_path() ~= g.path or c.line ~= g.line or c.col ~= g.col then clear_ghost(); return false end
  clear_ghost()
  editor.begin_undo_group()
  editor.insert(c.line, c.col, g.text)
  editor.end_undo_group()
  return true
end

-- =============================================================================
-- RENDERING
-- =============================================================================

local function sanitize(s)
  s = tostring(s or ""):gsub("\r", "")
  return (s:gsub("[%z\1-\8\11-\31\127]", " "))
end


local function part_md(p)
  if type(p) ~= "table" then return "" end
  local t = p.type
  if t == "text" then
    return sanitize(p.text)
  elseif t == "reasoning" then
    if not state.settings.show_reasoning then return "" end
    return "> " .. short(sanitize(p.text), 2000):gsub("\n", "\n> ")
  elseif t == "tool" then
    if not state.settings.show_tools then return "" end
    local st = p.state or {}
    local title = st.title or (st.input and (st.input.command or st.input.filePath or st.input.path or st.input.description)) or ""
    return "- `" .. tostring(st.status or "?") .. "` **" .. tostring(p.tool or p.name or "tool") .. "** " .. short(sanitize(title), 80)
  elseif t == "file" then
    return "- file: " .. sanitize(p.filename or p.url or "")
  elseif t == "patch" then
    return "- patch " .. sanitize(p.hash or p.id or "")
  elseif t == "retry" then
    return "- **retry** " .. short(sanitize(p.error and (p.error.message or p.error.name) or ""), 120)
  elseif t == "compaction" then
    return "- *compaction*"
  elseif t == "agent" then
    return "- @" .. sanitize(p.name or p.agent or "agent")
  elseif t == "subtask" then
    return "- subagent: " .. sanitize(p.agent or "") .. " " .. short(sanitize(p.description), 80)
  end
  return ""
end

local function render_message_md(m)
  local role = m.type or "?"
  local who = role
  if role == "assistant" then
    who = "assistant" .. (m.agent and (" [" .. m.agent .. "]") or "") .. (m.model and m.model.id and (" (" .. m.model.id .. ")") or "")
  elseif role == "user" then who = "you" end
  local out = { "**" .. who .. "**" }
  local n = 0
  for _, p in ipairs(m.content or m.parts or {}) do
    n = n + 1
    if n > 60 then table.insert(out, "… (" .. #(m.content or m.parts or {}) .. " parts)"); break end
    local s = part_md(p)
    if s ~= "" then table.insert(out, s) end
  end
  return table.concat(out, "\n\n")
end

local function render_composer(panel, sessionID)
  panel:divider()
  if #state.suggestions > 0 then
    panel:label({ text = "Suggestions (Tab to accept):", style = "muted" })
    local items = {}
    for i, s in ipairs(state.suggestions) do
      if i > 8 then break end
      table.insert(items, { id = tostring(i), label = s.label })
    end
    panel:list({ items = items, on_select = function(node)
      local i = tonumber(node.id)
      if i and state.suggestions[i] then state.composer = state.suggestions[i].value; state.suggestions = {}; panel:redraw() end
    end })
  end
  panel:input({
    value = state.composer,
    autofocus = true,
    placeholder = "Message… (@file @selection @session, /commands, Enter=send)",
    on_change = function(text)
      state.composer = text
      local old = #state.suggestions
      state.suggestions = compute_suggestions(text)
      if old > 0 or #state.suggestions > 0 then panel:redraw() end
    end,
    on_submit = function(text)
      state.composer = text
      send_prompt(sessionID)
      panel:redraw()
    end,
  })
  panel:hstack({ gap = 1, render = function(p)
    p:button({ label = "&Send", style = "filled", on_click = function() send_prompt(sessionID); panel:redraw() end })
    if state.busy[sessionID] then
      p:button({ label = "&Stop", on_click = function()
        api("POST", "/session/" .. enc(sessionID) .. "/interrupt", {}, function() refresh_messages(sessionID) end)
      end })
    end
    p:button({ label = "&New", on_click = function() create_session() end })
    p:button({ label = "&Refresh", on_click = function() refresh_messages(sessionID); refresh_sessions() end })
    p:button({ label = "&Settings", on_click = function() open_settings() end })
  end })
  local model = (state.providerID ~= "" and (state.providerID .. "/" .. state.modelID) or "model: session default")
  panel:label({ text = short(model .. (state.agent ~= "" and ("  agent:" .. state.agent) or ""), 90), style = "muted" })
end

function render_chat(panel, sessionID)
  state.chat_panels[sessionID] = panel
  local s = session_by_id(sessionID)
  panel:title({ text = "Chat: " .. short(s and s.title or sessionID, 40), badge = state.busy[sessionID] and "busy" or "idle" })
  if state.last_error then panel:label({ text = "⚠ " .. short(state.last_error, 100), style = "danger" }) end
  local msgs = state.messages[sessionID] or {}
  local total = #msgs
  local start = math.max(1, total - state.settings.chat_limit + 1)
  if start > 1 then panel:label({ text = "(showing last " .. (total - start + 1) .. " of " .. total .. ")", style = "muted" }) end
  local md = {}
  for i = start, total do table.insert(md, render_message_md(msgs[i])) end
  if #md > 0 then panel:markdown({ text = table.concat(md, "\n\n---\n\n"), follow = true }) else panel:label({ text = "No messages yet.", style = "muted" }) end
  render_composer(panel, sessionID)
end

local function session_label(s)
  local mark = session_busy(s.id) and "● " or ""
  return mark .. (s.title or s.id)
end

local function render_sidebar(panel)
  state.sidebar_panel = panel
  panel:hstack({ gap = 1, render = function(p)
    p:title({ text = "OpenCode", badge = state.connected and "●" or "○" })
    p:label({ text = state.connected and "connected" or "offline", style = state.connected and "success" or "danger" })
  end })
  panel:label({ text = short(BASE, 60), style = "muted" })
  panel:hstack({ gap = 1, render = function(p)
    p:button({ label = "&New", style = "filled", on_click = function() create_session() end })
    p:button({ label = "&Refresh", on_click = function() refresh_all(); panel:redraw() end })
    p:button({ label = "&Settings", on_click = function() open_settings() end })
  end })
  panel:label({ text = "Sessions (" .. #state.sessions .. ")", style = "muted" })
  local items = {}
  for _, s in ipairs(state.sessions) do
    if not s.parentID then
      table.insert(items, { id = s.id, label = session_label(s), badge = s.time and s.time.updated and os.date("%H:%M", math.floor(s.time.updated / 1000)) or nil })
    end
  end
  if #items == 0 then
    panel:label({ text = "(no sessions)", style = "muted" })
  else
    panel:tree({
      items = items,
      active = state.active,
      on_select = function(node) if node and node.id then open_session(node.id); panel:redraw() end end,
      node_menu = {
        { label = "Open", command = "open" },
        { label = "Rename", command = "rename" },
        { separator = true },
        { label = "Archive", command = "archive" },
        { label = "Delete", command = "delete", style = "danger" },
      },
      on_command = function(cmd, node)
        if not node or not node.id then return end
        if cmd == "open" then open_session(node.id); panel:redraw()
        elseif cmd == "rename" then
          ttt.command_line.show({ prefix = "Rename session: ", on_submit = function(t)
            if t and t ~= "" then patch_session(node.id, { title = t }) end
          end })
        elseif cmd == "archive" then patch_session(node.id, { archived = true })
        elseif cmd == "delete" then delete_session(node.id) end
      end,
    })
  end
  if state.last_error then panel:divider(); panel:label({ text = short(state.last_error, 100), style = "danger" }) end
end

-- =============================================================================
-- COMPOSER
-- =============================================================================

function compute_suggestions(text)
  local out = {}
  local q = text:match("@([%w%._%-/]*)$")
  if q then
    q = q:lower()
    local path = editor.file_path()
    if path and (q == "" or path:lower():find(q, 1, true)) then table.insert(out, { label = "@file " .. path, value = "@file " }) end
    if editor.selection().active and (q == "" or ("selection"):find(q, 1, true)) then table.insert(out, { label = "@selection", value = "@selection " }) end
    for _, s in ipairs(state.sessions) do
      local t = tostring(s.title or s.id)
      if q == "" or t:lower():find(q, 1, true) then table.insert(out, { label = "@session " .. short(t, 40), value = "@session " .. s.id .. " " }) end
      if #out > 20 then break end
    end
    return out
  end
  local c = text:match("^/([%w%-:]*)$")
  if c then
    c = c:lower()
    local builtins = {
      { name = "new", desc = "new chat" }, { name = "stop", desc = "stop the run" },
      { name = "explain", desc = "explain selection" }, { name = "fix", desc = "fix selection" },
      { name = "tests", desc = "write tests" }, { name = "doc", desc = "document selection" },
      { name = "review", desc = "review file" }, { name = "commit", desc = "commit message" },
      { name = "terminal", desc = "generate a command" }, { name = "suggest", desc = "inline suggestion" },
      { name = "clear", desc = "clear composer" },
    }
    for _, b in ipairs(builtins) do
      if c == "" or b.name:find(c, 1, true) then table.insert(out, { label = "/" .. b.name .. " - " .. b.desc, value = "/" .. b.name .. " " }) end
    end
    for _, cmd in ipairs(state.commands) do
      local name = tostring(cmd.name or cmd.id or "")
      if name ~= "" and (c == "" or name:lower():find(c, 1, true)) then
        table.insert(out, { label = "/" .. name .. " - " .. short(cmd.description or "", 40), value = "/" .. name .. " " })
      end
    end
    return out
  end
  return out
end

local function expand_mentions(text)
  local path = editor.file_path()
  local ctx = {}
  if text:find("@file", 1, true) and path then
    local buf = editor.buffer_lines()
    table.insert(ctx, "File " .. path .. ":\n```\n" .. table.concat(buf, "\n"):sub(1, 20000) .. "\n```")
    text = text:gsub("@file", path)
  end
  if text:find("@selection", 1, true) then
    local sel = editor.selection_text()
    if sel and sel ~= "" then
      table.insert(ctx, "Selection:\n```\n" .. sel .. "\n```")
      text = text:gsub("@selection", "(selection)")
    end
  end
  text = text:gsub("@session%s+(%S+)", function(id) return "(session " .. id .. ")" end)
  if #ctx > 0 then text = text .. "\n\n" .. table.concat(ctx, "\n\n") end
  return text
end

local function handle_slash(text, sessionID)
  local cmd, rest = text:match("^/([%w%-:]+)%s*(.*)$")
  if not cmd then return false end
  cmd = cmd:lower()
  if cmd == "new" then create_session()
  elseif cmd == "stop" then api("POST", "/session/" .. enc(sessionID) .. "/interrupt", {}, function() refresh_messages(sessionID) end)
  elseif cmd == "clear" then state.composer = ""
  elseif cmd == "explain" then copilot_actions.explain()
  elseif cmd == "fix" then copilot_actions.fix()
  elseif cmd == "tests" then copilot_actions.tests()
  elseif cmd == "doc" then copilot_actions.doc()
  elseif cmd == "review" then copilot_actions.review()
  elseif cmd == "commit" then copilot_actions.commit()
  elseif cmd == "terminal" then copilot_actions.terminal()
  elseif cmd == "suggest" then state.force_suggest = true; request_suggestion(); state.force_suggest = false
  else
    for _, c in ipairs(state.commands) do
      if (c.name or c.id) == cmd then
        api("POST", "/session/" .. enc(sessionID) .. "/command", { name = cmd, text = rest }, function(_, err)
          if err then toast("Command failed: " .. err, "error") else refresh_messages(sessionID) end
        end)
        return true
      end
    end
    return false
  end
  return true
end

function send_prompt(sessionID)
  if not sessionID then toast("No active session", "warning"); return end
  local text = state.composer
  if text == "" then return end
  if handle_slash(text, sessionID) then state.composer = ""; return end
  text = expand_mentions(text)
  local files = {}
  for _, a in ipairs(state.attach) do table.insert(files, { uri = a.uri, name = a.name }) end
  local body = { text = text }
  if #files > 0 then body.files = files end
  api("POST", "/session/" .. enc(sessionID) .. "/prompt", body, function(_, err)
    if err then toast("Send failed: " .. err, "error"); return end
    state.composer = ""
    state.attach = {}
    state.busy[sessionID] = true
    state.poll_until[sessionID] = os.time() + 120
    ttt.set_timeout(300, function() refresh_messages(sessionID) end)
    ttt.set_timeout(3000, function() refresh_sessions() end)
  end)
end

-- =============================================================================
-- SETTINGS DIALOG
-- =============================================================================

function open_settings()
  local provider_items = { { id = "", label = "(session default)" } }
  for _, p in ipairs(state.providers) do table.insert(provider_items, { id = p.id, label = p.name or p.id }) end
  local agent_items = { { id = "", label = "(session default)" } }
  for _, a in ipairs(state.agents) do table.insert(agent_items, { id = a.id, label = a.name or a.id }) end
  ttt.open_dialog({
    title = "OpenCode settings",
    width = 70,
    height = 24,
    render = function(panel)
      panel:dropdown({ label = "Provider", entries = provider_items, value = state.providerID, on_change = function(id)
        state.providerID = id; sset("providerID", id); panel:redraw()
      end })
      panel:input({ placeholder = "model id (blank = session default)", value = state.modelID, on_change = function(t)
        state.modelID = t; sset("modelID", t)
      end })
      panel:dropdown({ label = "Agent", entries = agent_items, value = state.agent, on_change = function(id)
        state.agent = id; sset("agent", id); panel:redraw()
      end })
      panel:checkbox({ label = "Inline suggestions (ghost text)", checked = state.settings.auto_suggest, on_change = function(v)
        state.settings.auto_suggest = v; sset("auto_suggest", v); panel:redraw()
      end })
      panel:checkbox({ label = "Show reasoning", checked = state.settings.show_reasoning, on_change = function(v)
        state.settings.show_reasoning = v; sset("show_reasoning", v); panel:redraw()
      end })
      panel:checkbox({ label = "Show tool calls", checked = state.settings.show_tools, on_change = function(v)
        state.settings.show_tools = v; sset("show_tools", v); panel:redraw()
      end })
      panel:dropdown({ label = "Copilot timeout", entries = {
        { id = "120000", label = "2 minutes" }, { id = "300000", label = "5 minutes" },
        { id = "600000", label = "10 minutes" },
      }, value = tostring(state.settings.timeout_ms), on_change = function(v)
        state.settings.timeout_ms = tonumber(v) or 300000; sset("timeout_ms", state.settings.timeout_ms); panel:redraw()
      end })
      panel:label({ text = "Server: " .. BASE, style = "muted" })
      panel:label({ text = "Auth: " .. (PASS ~= "" and "service credentials" or "none"), style = "muted" })
      panel:hstack({ gap = 1, render = function(p)
        p:button({ label = "&Close", on_click = function() ttt.close_dialog() end })
        p:button({ label = "&Refresh", on_click = function() refresh_all(); panel:redraw() end })
      end })
    end,
  })
end

-- =============================================================================
-- INIT / REGISTRATION
-- =============================================================================

ttt.set_interval(1000, function()
  if BASE == "" then
    BASE, PASS, AUTH_USER = discover()
    local auto = env("OPENCODE_SESSION", "")
    if auto ~= "" then open_session(auto) end
    refresh_all()
    pcall(function() ttt.set_status_item("right", "opencode", "OC") end)
    return
  end
  if #state.pending > 0 then
    local acts = state.pending
    state.pending = {}
    for _, fn in ipairs(acts) do pcall(fn) end
  end
  poll_asks()
  state.poll_ticks = state.poll_ticks + 1
  pcall(fs.write, "/tmp/opencode/main-tick.txt", "tick " .. state.poll_ticks .. " pending " .. #state.pending .. " asks " .. #state.asks)
  local id = state.active
  if id and state.poll_until[id] and os.time() <= state.poll_until[id] then refresh_messages(id) end
  if state.poll_ticks % 10 == 0 then refresh_sessions() end
end)

ttt.on_install(function() sset("installed", true) end)
ttt.on_uninstall(function()
  for _, k in ipairs(storage.keys()) do
    if tostring(k):sub(1, 9) == "opencode." then storage.remove(k) end
  end
end)

events.on("cursor.change", function()
  if state.ghost then
    local g = state.ghost
    local c = editor.cursor()
    if not g.path or g.path ~= editor.file_path() or c.line ~= g.line then clear_ghost() end
  end
  if state.settings.auto_suggest and not state.action_busy then
    if state._suggest_timer then ttt.clear_timeout(state._suggest_timer) end
    state._suggest_timer = ttt.set_timeout(state.settings.suggest_delay, function()
      state._suggest_timer = nil
      request_suggestion()
    end)
  end
end)

events.on("editor.change", function() clear_ghost() end)

local cmds = {
  { id = "opencode_agent.new", title = "New chat", handler = function() create_session() end },
  { id = "opencode_agent.refresh", title = "Refresh", handler = function() refresh_all() end },
  { id = "opencode_agent.open", title = "Open active chat", handler = function() if state.active then ensure_chat_tab(state.active) else toast("No active session", "warning") end end },
  { id = "opencode_agent.sidebar", title = "Show sidebar", handler = function() ttt.focus_panel("sidebar") end },
  { id = "opencode_agent.rename_active", title = "Rename active session", handler = function()
    local id = state.active or (state.sessions[1] and state.sessions[1].id)
    if not id then toast("No session", "warning"); return end
    ttt.command_line.show({ prefix = "Rename session: ", on_submit = function(t)
      if t and t ~= "" then patch_session(id, { title = t }) end
    end })
  end },
  { id = "opencode_agent.archive_active", title = "Archive active session", handler = function()
    local id = state.active or (state.sessions[1] and state.sessions[1].id)
    if id then patch_session(id, { archived = true }) else toast("No session", "warning") end
  end },
  { id = "opencode_agent.delete_active", title = "Delete active session", handler = function()
    local id = state.active or (state.sessions[1] and state.sessions[1].id)
    if id then delete_session(id) else toast("No session", "warning") end
  end },
  { id = "opencode_agent.settings", title = "Settings", handler = function() open_settings() end },
  { id = "opencode_agent.send", title = "Send prompt", handler = function() send_prompt(state.active) end },
  { id = "opencode_agent.explain", title = "Explain selection", handler = function() copilot_actions.explain() end },
  { id = "opencode_agent.fix", title = "Fix selection", handler = function() copilot_actions.fix() end },
  { id = "opencode_agent.improve", title = "Improve selection", handler = function() copilot_actions.improve() end },
  { id = "opencode_agent.tests", title = "Write tests", handler = function() copilot_actions.tests() end },
  { id = "opencode_agent.doc", title = "Document selection", handler = function() copilot_actions.doc() end },
  { id = "opencode_agent.review", title = "Review file", handler = function() copilot_actions.review() end },
  { id = "opencode_agent.commit", title = "Commit message", handler = function() copilot_actions.commit() end },
  { id = "opencode_agent.terminal", title = "Generate command", handler = function() copilot_actions.terminal() end },
  { id = "opencode_agent.suggest", title = "Suggest at cursor", handler = function() state.force_suggest = true; request_suggestion(); state.force_suggest = false end },
  { id = "opencode_agent.accept", title = "Accept suggestion", handler = function() accept_ghost() end },
}

ttt.register({
  sidebar = {
    title = "OpenCode",
    icon = { plain = "O", nerd = "\239\132\161" },
    render = function(panel) render_sidebar(panel) end,
    on_event = function(ev)
      if ev and ev.type == "key" and ev.key == "n" and ev.mod == "ctrl" then create_session(); return true end
      return false
    end,
  },
  bottom = {
    title = "OC Agent",
    render = function(panel)
      state.bottom_panel = panel
      panel:hstack({ gap = 2, render = function(p)
        p:label({ text = state.connected and "connected" or "offline", style = state.connected and "success" or "danger" })
        p:label({ text = "session=" .. tostring(state.active or "-") })
        if state.action_busy then p:label({ text = state.action_label or "working…", style = "warning" }) end
        if state.ghost then p:label({ text = "Tab accepts suggestion", style = "muted" }) end
      end })
      if state.last_error then panel:label({ text = short(state.last_error, 120), style = "danger" }) end
      if state.tests_lines then
        panel:divider()
        panel:markdown({ text = "```lua\n" .. table.concat(state.tests_lines, "\n") .. "\n```" })
      end
    end,
  },
  commands = cmds,
  keybindings = {
    { key = "ctrl+k o", command = "opencode_agent.open" },
    { key = "ctrl+k n", command = "opencode_agent.new" },
    { key = "ctrl+k r", command = "opencode_agent.refresh" },
    { key = "ctrl+k s", command = "opencode_agent.send" },
    { key = "ctrl+k e", command = "opencode_agent.explain" },
    { key = "ctrl+k f", command = "opencode_agent.fix" },
    { key = "ctrl+k t", command = "opencode_agent.tests" },
    { key = "ctrl+k d", command = "opencode_agent.doc" },
    { key = "ctrl+k v", command = "opencode_agent.review" },
    { key = "ctrl+k c", command = "opencode_agent.commit" },
    { key = "ctrl+k x", command = "opencode_agent.terminal" },
    { key = "ctrl+k g", command = "opencode_agent.suggest" },
    { key = "ctrl+k a", command = "opencode_agent.accept" },
    { key = "ctrl+k ,", command = "opencode_agent.settings" },
  },
})

events.on("key.press", function(ev)
  if state.ghost and ev.key == "Tab" then return accept_ghost() end
  if state.ghost and ev.key == "Escape" then clear_ghost(); return true end
  return false
end)
