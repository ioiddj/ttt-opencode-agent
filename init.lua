local ttt = require("ttt")
local json = require("ttt.json")
local net = require("ttt.net")
local sys = require("ttt.system")
local fs = require("ttt.fs")

local function env(name, default)
  local v = sys.env(name)
  if v == nil or v == "" then return default end
  return v
end

-- 0-click config: env or default local opencode server
local BASE = env("OPENCODE_URL", env("OPENCODE_SERVER", "http://127.0.0.1:4096")):gsub("/+$", "")
local AUTH_USER = env("OPENCODE_SERVER_USERNAME", "opencode")
local AUTH_PASS = env("OPENCODE_SERVER_PASSWORD", "")
local DIR = ttt.plugin_dir() or "."

local state = {
  sessions = {},
  active = nil,
  messages = {}, -- [sessionID] = { {info=..., parts=...}, ... }
  statuses = {},
  providers = {},
  defaults = {},
  provider_items = {},
  model_items = {},
  skills = {},
  commands = {},
  files = {},
  tabs = {}, -- [sessionID] = true
  expanded_subagents = {}, -- [partID] = bool
  expanded_tools = {}, -- [partID] = bool
  composer = {
    text = "",
    providerID = "",
    modelID = "",
    variant = "",
    agent = "",
    suggestion = "",
    suggestion_kind = "",
    attach = {}, -- { {mime,url,filename} }
    file_query = "",
  },
  logs = {},
  last_error = nil,
  poll_ms = 4000,
  connected = false,
  _state_loaded_at = 0,
  _state_size = 0,
  _state_has = false,
  _caps = { net_get = "auto", net_post = "auto", fs_read = "auto", exec = "auto" }, -- auto|native|bridge
}

local function log(msg)
  ttt.log("info", "[opencode-chat] " .. tostring(msg))
end
local function logerr(msg)
  state.last_error = tostring(msg)
  ttt.log("error", "[opencode-chat] " .. tostring(msg))
end

local function enc(s)
  return (tostring(s):gsub("([^%w%-%._~])", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function decode_json(body)
  if not body or body == "" then return nil end
  local ok, v = pcall(json.decode, body)
  if ok then return v end
  return nil
end

local function b64encode(s)
  local t = { 'A','B','C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z','a','b','c','d','e','f','g','h','i','j','k','l','m','n','o','p','q','r','s','t','u','v','w','x','y','z','0','1','2','3','4','5','6','7','8','9','+','/' }
  local out = {}
  local i = 1
  while i <= #s do
    local b1,b2,b3 = string.byte(s,i), string.byte(s,i+1) or 0, string.byte(s,i+2) or 0
    local n = b1*65536 + b2*256 + b3
    local c1 = math.floor(n/262144) % 64 + 1
    local c2 = math.floor(n/4096) % 64 + 1
    local c3 = math.floor(n/64) % 64 + 1
    local c4 = n % 64 + 1
    table.insert(out, t[c1]..t[c2]..((i+1<=#s) and t[c3] or '=')..((i+2<=#s) and t[c4] or '='))
    i = i + 3
  end
  return table.concat(out)
end

local function auth_headers(extra)
  local h = extra or {}
  h["Accept"] = h["Accept"] or "application/json"
  if AUTH_PASS ~= "" then
    h["Authorization"] = "Basic " .. b64encode(AUTH_USER .. ":" .. AUTH_PASS)
  end
  return h
end

local function try_urls(path)
  local base = BASE
  local urls = { base .. path }
  if not base:match("/api$") then table.insert(urls, 1, base .. "/api" .. path) end
  return urls
end

local BRIDGE = env("OC_BRIDGE_URL", "http://127.0.0.1:4097"):gsub("/+$", "")
local STATE_FILE = env("OC_STATE_FILE", (ttt.plugin_dir() or "/home/user/.config/ttt/plugins/opencode-chat") .. "/state.json")
local REQ_FILE = env("OC_REQ_FILE", (ttt.plugin_dir() or "/home/user/.config/ttt/plugins/opencode-chat") .. "/req.json")
local _fs_available = nil -- nil=unknown, true/false after probe

local function unwrap(v)
  if type(v) == "table" and v.data ~= nil and v.error == nil then return v.data end
  return v
end

local function cap_allow(name)
  local v = (state._caps and state._caps[name]) or "auto"
  if v == "bridge" or v == "off" or v == false then return false end
  return true
end
local function cap_mark(name, ok)
  if not state._caps then state._caps = {} end
  if ok then state._caps[name] = "native" else state._caps[name] = "bridge" end
end

local function http_get(path)
  local last_err = "no response"
  local has_net_get = net and type(net.get) == "function"
  if cap_allow("net_get") and has_net_get then
    for _, url in ipairs(try_urls(path)) do
      local ok, res = pcall(function() return net.get(url, { headers = auth_headers({}) }) end)
      if not ok then
        last_err = tostring(res)
      elseif not res then
        last_err = "no response"
      elseif res.status == 401 then
        cap_mark("net_get", true)
        last_err = "HTTP 401 (set OPENCODE_SERVER_PASSWORD)"
      elseif res.status and res.status >= 400 then
        cap_mark("net_get", true)
        last_err = "HTTP " .. tostring(res.status)
      else
        cap_mark("net_get", true)
        return unwrap(decode_json(res.body)), nil
      end
    end
    -- fallback: bridge (handles auth)
    local burl = BRIDGE .. "/proxy?method=GET&path=" .. enc(path)
    local ok2, res2 = pcall(function() return net.get(burl, { headers = { ["Accept"] = "application/json" } }) end)
    if ok2 and type(res2) == "table" and res2.status and res2.status < 400 then
      cap_mark("net_get", true)
      return unwrap(decode_json(res2.body)), nil
    elseif ok2 and type(res2) == "table" and res2.status then
      last_err = "HTTP " .. tostring(res2.status) .. " (bridge)"
    elseif not ok2 then
      cap_mark("net_get", false)
      last_err = tostring(res2)
    end
  elseif cap_allow("net_get") and not has_net_get then
    cap_mark("net_get", false)
    last_err = "net.get unavailable"
  end
  return nil, last_err
end

local function _req_id()
  return "r" .. tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
end

local function _queue_req(req)
  local has_fs_write = fs and type(fs.write) == "function"
  if not has_fs_write then
    cap_mark("fs_read", false)
    return false, "fs.write unavailable", (req and req.id)
  end
  req = req or {}
  if not req.id then req.id = _req_id() end
  if not req.status then req.status = "queued" end
  req.ts = req.ts or os.time()
  local payload = json.encode(req)
  local tmp = REQ_FILE .. ".tmp"
  local ok, err = pcall(function()
    fs.write(tmp, payload)
    if os and type(os.rename) == "function" then
      local rok, _ = os.rename(tmp, REQ_FILE)
      if not rok then
        fs.write(REQ_FILE, payload)
        pcall(function() os.remove(tmp) end)
      end
    else
      fs.write(REQ_FILE, payload)
    end
  end)
  if ok then
    cap_mark("fs_read", true)
    return true, nil, req.id
  end
  local msg = tostring(err)
  if msg:lower():find("not available", 1, true) or msg:lower():find("filesystem api", 1, true) then
    cap_mark("fs_read", false)
  end
  return false, msg, req.id
end

local function _mark_req(id, status)
  if not id then return false end
  local has_fs = fs and type(fs.read) == "function" and type(fs.write) == "function"
  if not has_fs then return false end
  local ok, raw = pcall(function() return fs.read(REQ_FILE) end)
  if not ok or type(raw) ~= "string" or raw == "" then return false end
  local req = decode_json(raw)
  if type(req) ~= "table" or req.id ~= id then return false end
  req.status = status
  req.status_ts = os.time()
  local payload = json.encode(req)
  local tmp = REQ_FILE .. ".tmp"
  local wrote = false
  local wok = pcall(function()
    fs.write(tmp, payload)
    -- confirm target still holds this req before overwrite (avoid resurrecting a syncer-claimed file)
    local ok2, raw2 = pcall(function() return fs.read(REQ_FILE) end)
    if not ok2 or type(raw2) ~= "string" then pcall(function() os.remove(tmp) end) return end
    local cur = decode_json(raw2)
    if type(cur) ~= "table" or cur.id ~= id then pcall(function() os.remove(tmp) end) return end
    if os and type(os.rename) == "function" then
      local rok, _ = os.rename(tmp, REQ_FILE)
      if not rok then fs.write(REQ_FILE, payload); pcall(function() os.remove(tmp) end) end
    else
      fs.write(REQ_FILE, payload)
      pcall(function() os.remove(tmp) end)
    end
    wrote = true
  end)
  return (wok and wrote) and true or false
end

local function http_post(path, body_tbl)
  local body = json.encode(body_tbl or {})
  local req = { id = _req_id(), type = "http_post", path = path, body = body_tbl or {}, ts = os.time(), status = "queued" }
  local qok, qerr, rid = _queue_req(req)
  -- Mark in-flight before direct transport so syncer can skip duplicate send.
  local can_direct = cap_allow("net_post") or cap_allow("net_get")
  local marked = false
  if qok and can_direct then marked = _mark_req(rid, "inflight") end
  local has_net_post = net and type(net.post) == "function"
  local has_net_get = net and type(net.get) == "function"
  if marked and cap_allow("net_post") and has_net_post then
    for _, url in ipairs(try_urls(path)) do
      local ok, res = pcall(function() return net.post(url, body, { headers = auth_headers({ ["Content-Type"] = "application/json" }) }) end)
      if ok and type(res) == "table" and res.status then
        cap_mark("net_post", true)
        if res.status == 401 then _mark_req(rid, "done"); return nil, "HTTP 401 (set OPENCODE_SERVER_PASSWORD)" end
        if res.status >= 400 then _mark_req(rid, "done"); return nil, "HTTP " .. tostring(res.status) .. ": " .. tostring((res.body or ""):sub(1,200)) end
        _mark_req(rid, "done")
        return unwrap(decode_json(res.body)), nil
      end
    end
    cap_mark("net_post", false)
  elseif marked and cap_allow("net_post") and not has_net_post then
    cap_mark("net_post", false)
  end
  if marked and cap_allow("net_get") and has_net_get then
    local url = BRIDGE .. "/proxy?method=POST&path=" .. enc(path) .. "&body=" .. enc(body)
    local ok, res = pcall(function() return net.get(url, { headers = { ["Accept"] = "application/json" } }) end)
    if ok and type(res) == "table" and res.status then
      cap_mark("net_get", true)
      if res.status == 401 then _mark_req(rid, "done"); return nil, "HTTP 401 (set OPENCODE_SERVER_PASSWORD)" end
      if res.status >= 400 then _mark_req(rid, "done"); return nil, "HTTP " .. tostring(res.status) .. ": " .. tostring((res.body or ""):sub(1,200)) end
      _mark_req(rid, "done")
      return unwrap(decode_json(res.body)), nil
    end
    if not ok then cap_mark("net_get", false) end
  end
  if marked then
    if not _mark_req(rid, "queued") then
      -- direct send failed and status flip failed (e.g. syncer claimed file); requeue if file is gone to avoid loss
      local can_read = fs and type(fs.read) == "function"
      local okr, rawr = false, nil
      if can_read then okr, rawr = pcall(function() return fs.read(REQ_FILE) end) end
      if can_read and ((not okr) or type(rawr) ~= "string" or rawr == "") then
        local rq = { id = rid, type = req.type, path = req.path, body = req.body, ts = req.ts, status = "queued" }
        if req.sessionID then rq.sessionID = req.sessionID end
        if req.title then rq.title = req.title end
        pcall(function() _queue_req(rq) end)
      end
    end
  end -- direct transport failed; let syncer drain
  if qok then return nil, "queued (transport unavailable)" end
  return nil, "transport unavailable (net/fs disabled): " .. tostring(qerr or "queue failed")
end

local function _read_state_content(force)
  -- Feature-flagged fs.read (native) then bridge fallback.
  local max_state_bytes = 2 * 1024 * 1024
  if cap_allow("fs_read") and _fs_available ~= false then
    local has_fs_read = fs and type(fs.read) == "function"
    if not has_fs_read then
      _fs_available = false
      cap_mark("fs_read", false)
    else
      local ok, content, err2 = pcall(function() return fs.read(STATE_FILE) end)
      if ok and type(content) == "string" and content ~= "" then
        if #content > max_state_bytes then
          _fs_available = true
          cap_mark("fs_read", true)
          return nil, "state too large (" .. tostring(#content) .. " bytes)"
        end
        _fs_available = true
        cap_mark("fs_read", true)
        return content, nil
      end
      if ok and (content == nil or content == "") then
        local e2 = tostring(err2 or "")
        if e2:lower():find("not available", 1, true) or e2:lower():find("filesystem api", 1, true) then
          _fs_available = false
          cap_mark("fs_read", false)
        else
          return nil, "state unreadable: " .. tostring(content) .. " e2=" .. e2 .. " path=" .. tostring(STATE_FILE)
        end
      else
        local msg = tostring(content)
        if msg:lower():find("not available", 1, true) or msg:lower():find("filesystem api", 1, true) then
          _fs_available = false
          cap_mark("fs_read", false)
        else
          return nil, "state read error: " .. msg
        end
      end
    end
  end
  -- Bridge fallback (localhost). Only attempted when net.get is not known-broken.
  if not cap_allow("net_get") then return nil, "state unavailable (fs+net disabled)" end
  local has_net_get = net and type(net.get) == "function"
  if not has_net_get then cap_mark("net_get", false); return nil, "net.get unavailable" end
  local url = BRIDGE .. "/state?path=" .. enc(STATE_FILE)
  local ok, res = pcall(function() return net.get(url, { headers = { ["Accept"] = "application/json" } }) end)
  if not ok then cap_mark("net_get", false); return nil, "state bridge error: " .. tostring(res) end
  if type(res) ~= "table" then cap_mark("net_get", false); return nil, "state bridge res type=" .. type(res) .. " v=" .. tostring(res) end
  cap_mark("net_get", true)
  local body = res.body or res.data or res.text
  if not body or body == "" then
    local keys = {}
    for k,_ in pairs(res) do table.insert(keys, tostring(k)) end
    return nil, "state bridge empty status=" .. tostring(res.status) .. " keys=" .. table.concat(keys, ",")
  end
  if res.status and res.status >= 400 then return nil, "state bridge HTTP " .. tostring(res.status) end
  if type(body) == "string" and #body > max_state_bytes then
    return nil, "state too large (" .. tostring(#body) .. " bytes)"
  end
  return body, nil
end

local function load_state_file(force)
  local now = os.clock()
  if not force and state._state_loaded_at > 0 and (now - state._state_loaded_at) < 3.0 then
    return state._state_has
  end
  state._state_loaded_at = now
  -- (env seed removed; use OpenCode Chat: Load Demo State command for smoke)
  local content, err = _read_state_content(force)
  if not content then
    state._state_has = false
    state.last_error = err
    return false
  end
  if not force and #content == (state._state_size or 0) then
    state._state_has = true
    return true
  end
  local data = decode_json(content)
  if type(data) ~= "table" then
    state._state_has = false
    state.last_error = "state file parse failed (" .. tostring(#content) .. " bytes)"
    return false
  end
  state._state_size = #content
  state._dirty = true
  if type(data.sessions) == "table" then
    local list = {}
    for _, ss in ipairs(data.sessions) do
      if type(ss) == "table" and not (ss.time and ss.time.archived) then table.insert(list, ss) end
    end
    table.sort(list, function(a,b) return ((a.time and a.time.updated) or 0) > ((b.time and b.time.updated) or 0) end)
    state.sessions = list
  end
  if type(data.statuses) == "table" then state.statuses = data.statuses end
  if type(data.providers) == "table" then
    state.providers = data.providers
    state.defaults = data.defaults or {}
    local pitems = {}
    local mitems = {}
    for _, p in ipairs(state.providers) do
      table.insert(pitems, { id = p.id, label = p.name or p.id })
      local models = p.models or {}
      if type(models) == "table" then
        for mid, m in pairs(models) do
          local model = m
          if type(m) ~= "table" then model = { id = mid, name = tostring(mid) } end
          local id = model.id or mid
          local name = model.name or id
          table.insert(mitems, { id = p.id .. "/" .. id, providerID = p.id, modelID = id, label = (p.name or p.id) .. " / " .. name, name = name, reasoning = model.reasoning, attachment = model.attachment, variants = model.variants })
        end
      end
    end
    table.sort(pitems, function(a,b) return a.label < b.label end)
    table.sort(mitems, function(a,b) return a.label < b.label end)
    state.provider_items = pitems
    state.model_items = mitems
    if state.composer.providerID == "" and #mitems > 0 then
      local first = mitems[1]
      state.composer.providerID = first.providerID
      state.composer.modelID = first.modelID
    end
  end
  if type(data.skills) == "table" then state.skills = data.skills end
  if type(data.commands) == "table" then state.commands = data.commands end
  if type(data.messages) == "table" then
    for k,v in pairs(data.messages) do state.messages[k] = v end
  end
  state.connected = data.ok == true
  state.last_error = (data.error and tostring(data.error)) or nil
  state._state_has = true
  return true
end

local function refresh_sessions(force)
  if load_state_file(force) then return end
  -- No state file: try HTTP only when explicitly forced (manual refresh)
  if not force then return end
  local data, err = http_get("/session?roots=true")
  if err then
    state.connected = false
    state.last_error = state.last_error or err
    return
  end
  state.connected = true
  local list = {}
  if type(data) == "table" then
    for _, s in ipairs(data) do
      if type(s) == "table" and not (s.time and s.time.archived) then table.insert(list, s) end
    end
  end
  table.sort(list, function(a,b) return ((a.time and a.time.updated) or 0) > ((b.time and b.time.updated) or 0) end)
  state.sessions = list
end

local function refresh_statuses()
  local data = http_get("/session/status")
  if type(data) == "table" then state.statuses = data end
end

local function refresh_providers()
  local data = http_get("/config/providers")
  if type(data) ~= "table" then return end
  local providers = data.providers or {}
  state.providers = providers
  state.defaults = data.default or {}
  local pitems = {}
  local mitems = {}
  for _, p in ipairs(providers) do
    table.insert(pitems, { id = p.id, label = p.name or p.id })
    local models = p.models or {}
    -- models may be map
    if type(models) == "table" then
      for mid, m in pairs(models) do
        local model = m
        if type(m) ~= "table" then model = { id = mid, name = tostring(mid) } end
        local id = model.id or mid
        local name = model.name or id
        table.insert(mitems, { id = p.id .. "/" .. id, providerID = p.id, modelID = id, label = (p.name or p.id) .. " / " .. name, name = name, reasoning = model.reasoning, attachment = model.attachment, variants = model.variants })
      end
    end
  end
  table.sort(pitems, function(a,b) return a.label < b.label end)
  table.sort(mitems, function(a,b) return a.label < b.label end)
  state.provider_items = pitems
  state.model_items = mitems
  -- default selection
  if state.composer.providerID == "" and #mitems > 0 then
    local first = mitems[1]
    state.composer.providerID = first.providerID
    state.composer.modelID = first.modelID
  end
end

local function refresh_skills()
  local data = http_get("/app/skills")
  if type(data) == "table" then state.skills = data end
end

local function refresh_commands()
  local data = http_get("/command")
  if type(data) == "table" then state.commands = data end
end

local function refresh_messages(sessionID, allow_http)
  if not sessionID or sessionID == "" then return end
  load_state_file()
  if state.messages[sessionID] then return end
  if not allow_http then return end
  local data, err = http_get("/session/" .. enc(sessionID) .. "/message?limit=200")
  if err then logerr("messages: " .. err); return end
  if type(data) == "table" then state.messages[sessionID] = data end
end

local function current_messages()
  if not state.active then return {} end
  return state.messages[state.active] or {}
end

local function session_status(id)
  local s = state.statuses[id]
  if type(s) == "table" and s.type then return s.type end
  return "idle"
end

local function session_label(s)
  local st = session_status(s.id)
  local mark = ""
  if st == "busy" then mark = "* " elseif st == "retry" then mark = "! " end
  return mark .. (s.title or s.slug or s.id)
end


local function short(s, n)
  s = tostring(s or ""):gsub("\n", " ")
  if #s <= n then return s end
  return s:sub(1, n - 1) .. "…"
end

local function tool_summary(part)
  local st = part.state or {}
  local input = st.input or {}
  local name = part.tool or part.name or "tool"
  local title = st.title or input.description or input.filePath or input.path or input.command or input.pattern or input.url or input.query or ""
  local status = st.status or "unknown"
  return name, tostring(title), status
end

local function last_action(messages)
  local last = "no activity"
  for i = #messages, 1, -1 do
    local msg = messages[i]
    local parts = msg.parts or {}
    for j = #parts, 1, -1 do
      local p = parts[j]
      if p.type == "tool" then
        local name, title, status = tool_summary(p)
        return status .. ": " .. name .. (title ~= "" and (" - " .. short(title, 60)) or "")
      elseif p.type == "text" and p.text and p.text ~= "" then
        return "text: " .. short(p.text, 70)
      elseif p.type == "reasoning" and p.text and p.text ~= "" then
        return "reasoning: " .. short(p.text, 70)
      end
    end
  end
  return last
end

local function find_model(providerID, modelID)
  for _, m in ipairs(state.model_items) do
    if m.providerID == providerID and m.modelID == modelID then return m end
  end
  return nil
end

local function current_model()
  return find_model(state.composer.providerID, state.composer.modelID)
end

local function model_supports_reasoning()
  local m = current_model()
  if not m then return false end
  if m.reasoning then return true end
  if type(m.variants) == "table" then
    for _ in pairs(m.variants) do return true end
  end
  return false
end


local function ensure_session_tab(sessionID)
  local s = nil
  for _, it in ipairs(state.sessions) do if it.id == sessionID then s = it break end end
  if not s then
    local data = http_get("/session/" .. enc(sessionID))
    if type(data) == "table" then s = data end
  end
  local title = (s and (s.title or s.slug)) or ("Chat " .. sessionID:sub(1,8))
  local tab_id = "occhat:" .. sessionID
  ttt.open_tab({
    id = tab_id,
    title = "Chat: " .. short(title, 24),
    render = function(panel) render_chat_tab(panel, sessionID) end,
  })
  pcall(ttt.focus_tab, tab_id)
  state.tabs[sessionID] = true
  refresh_messages(sessionID)
end

local function open_session(sessionID)
  state.active = sessionID
  ensure_session_tab(sessionID)
end

local function create_new_session()
  -- Fire-and-forget: queue create request; keep UI responsive.
  local qok, qerr = _queue_req({ type = "create_session", title = "New chat" })
  if qok then
    log("create queued")
    if (not state.active) and #state.sessions > 0 then open_session(state.sessions[1].id) end
    ttt.set_timeout(2000, function() refresh_sessions(true); if #state.sessions > 0 then open_session(state.sessions[1].id) end end)
    state.last_error = nil
    return
  end
  -- Fallback: direct transport (feature-flagged inside http_post)
  local data, err = http_post("/session", { title = "New chat" })
  if err then
    logerr("create session: " .. err .. " (queue: " .. tostring(qerr) .. ")")
    if (not state.active) and #state.sessions > 0 then open_session(state.sessions[1].id) end
    return
  end
  if type(data) == "table" and data.id then
    refresh_sessions(true)
    open_session(data.id)
  elseif #state.sessions > 0 then
    open_session(state.sessions[1].id)
  end
end

local function send_prompt()
  if not state.active then
    if #state.sessions > 0 then
      open_session(state.sessions[1].id)
      state.last_error = nil
    else
      logerr("no active session"); return
    end
  end
  local text = tostring(state.composer.text or "")
  if text == "" then return end
  local parts = {}
  table.insert(parts, { type = "text", text = text:sub(1, 16000) })
  local attach = state.composer.attach or {}
  for i, a in ipairs(attach) do
    if i > 5 then break end
    table.insert(parts, { type = "file", mime = a.mime, url = a.url, filename = a.filename })
  end
  local body = { parts = parts }
  if state.composer.providerID ~= "" and state.composer.modelID ~= "" then
    body.model = { providerID = state.composer.providerID, modelID = state.composer.modelID }
  end
  if state.composer.agent ~= "" then body.agent = state.composer.agent end
  if state.composer.variant ~= "" then body.variant = state.composer.variant end
  -- Fire-and-forget: queue request file for syncer/bridge drain.
  local qok, qerr = _queue_req({ type = "prompt", sessionID = state.active, body = body })
  if not qok then
    -- last-resort transport attempt (may be disabled in this runtime)
    local _, err = http_post("/session/" .. enc(state.active) .. "/prompt_async", body)
    if err then logerr("send: " .. err .. " (queue: " .. tostring(qerr) .. ")"); return end
  else
    log("prompt queued")
  end
  state.composer.text = ""
  state.composer.suggestion = ""
  state.composer.attach = {}
  state.last_error = nil
  refresh_messages(state.active)
end

local function toggle(id, tbl)
  tbl[id] = not tbl[id]
end

local function render_part(panel, part, sessionID, depth)
  local prefix = string.rep("  ", depth or 0)
  if part.type == "text" then
    local txt = tostring(part.text or "")
    if txt ~= "" then
      panel:label({ text = prefix .. txt, style = (part.synthetic and "muted" or "default") })
    end
  elseif part.type == "reasoning" then
    local key = "reason:" .. tostring(part.id or ("r" .. math.random(100000)))
    local expanded = state.expanded_tools[key]
    local txt = tostring(part.text or "")
    panel:button({
      label = prefix .. (expanded and "v " or "> ") .. "reasoning (" .. tostring(#txt) .. " chars)",
      on_click = function() toggle(key, state.expanded_tools); panel:redraw() end,
    })
    if expanded and txt ~= "" then
      panel:label({ text = prefix .. "  " .. short(txt, 4000), style = "muted" })
    end
  elseif part.type == "tool" then
    local name, title, status = tool_summary(part)
    local key = "tool:" .. tostring(part.id or (name .. tostring(math.random(100000))))
    local expanded = state.expanded_tools[key]
    local icon = status == "completed" and "+" or (status == "running" and "*" or (status == "error" and "x" or "?"))
    panel:button({
      label = prefix .. (expanded and "v " or "> ") .. "[" .. icon .. "] " .. tostring(name) .. (title ~= "" and (" " .. short(title, 80)) or "") .. " (" .. tostring(status) .. ")",
      on_click = function() toggle(key, state.expanded_tools); panel:redraw() end,
    })
    if expanded then
      local st = part.state or {}
      local input = st.input or {}
      local meta = st.metadata or {}
      -- show command / path / key args
      if input.command then panel:label({ text = prefix .. "  $ " .. short(tostring(input.command), 300), style = "muted" }) end
      if input.filePath then panel:label({ text = prefix .. "  file: " .. tostring(input.filePath), style = "muted" }) end
      if input.path and not input.filePath then panel:label({ text = prefix .. "  path: " .. tostring(input.path), style = "muted" }) end
      if input.description and not input.command then panel:label({ text = prefix .. "  desc: " .. short(tostring(input.description), 200), style = "muted" }) end
      if st.output and st.output ~= "" then
        panel:label({ text = prefix .. "  output: " .. short(tostring(st.output), 800), style = "muted" })
      end
      if st.error and st.error ~= "" then
        panel:label({ text = prefix .. "  error: " .. short(tostring(st.error), 400), style = "danger" })
      end
      if meta.exit ~= nil then panel:label({ text = prefix .. "  exit: " .. tostring(meta.exit), style = "muted" }) end
    end
  elseif part.type == "subtask" then
    local key = "sub:" .. part.id
    local expanded = state.expanded_subagents[key]
    local child = nil
    -- try to find child session by agent/description match in sessions
    for _, s in ipairs(state.sessions) do
      if s.parentID == sessionID and (s.title == part.description or s.title == part.agent) then child = s break end
    end
    local childLast = "no child session linked"
    if child then
      -- Render path: use cached messages only (no sync fs/net). Manual Refresh loads missing child messages.
      local msgs = state.messages[child.id] or {}
      childLast = last_action(msgs)
    end
    panel:button({
      label = prefix .. (expanded and "v " or "> ") .. "subagent: " .. tostring(part.agent or "agent") .. " - " .. short(tostring(part.description or ""), 50),
      on_click = function() toggle(key, state.expanded_subagents); panel:redraw() end,
    })
    panel:label({ text = prefix .. "  last: " .. short(childLast, 120), style = "muted" })
    if expanded then
      panel:label({ text = prefix .. "  prompt: " .. short(tostring(part.prompt or ""), 300), style = "muted" })
      if child then
        panel:label({ text = prefix .. "  child session: " .. child.id, style = "muted" })
        local msgs = state.messages[child.id] or {}
        for _, m in ipairs(msgs) do
          local info = m.info or {}
          local role = info.role or "?"
          panel:label({ text = prefix .. "  [" .. role .. "]", style = role == "user" and "default" or "muted" })
          for _, p in ipairs(m.parts or {}) do render_part(panel, p, child.id, (depth or 0) + 2) end
        end
      end
    end
  elseif part.type == "agent" then
    panel:label({ text = prefix .. "@agent " .. tostring(part.name or ""), style = "muted" })
  elseif part.type == "file" then
    panel:label({ text = prefix .. "[file] " .. tostring(part.filename or part.url or ""), style = "muted" })
  elseif part.type == "step-start" then
    panel:label({ text = prefix .. "-- step start --", style = "muted" })
  elseif part.type == "step-finish" then
    panel:label({ text = prefix .. "-- step finish (" .. tostring(part.reason or "") .. ") --", style = "muted" })
  elseif part.type == "patch" then
    local files = part.files or {}
    panel:label({ text = prefix .. "[patch] " .. tostring(#files) .. " file(s)", style = "muted" })
  elseif part.type == "retry" then
    panel:label({ text = prefix .. "[retry] " .. short(tostring((part.error and part.error.data and part.error.data.message) or part.error and part.error.name or ""), 120), style = "warning" })
  elseif part.type == "compaction" then
    panel:label({ text = prefix .. "[compaction]", style = "muted" })
  else
    -- unknown part: show type
    panel:label({ text = prefix .. "[" .. tostring(part.type) .. "]", style = "muted" })
  end
end


local function compute_suggestions()
  local text = tostring(state.composer.text or "")
  local sug = {}
  -- @ references
  local at = text:match(".*@([%w%._%-/]*)$") 
  if at ~= nil then
    local q = at:lower()
    for _, sk in ipairs(state.skills or {}) do
      local name = tostring(sk.name or "")
      if q == "" or name:lower():find(q, 1, true) then table.insert(sug, { kind="skill", label="@skill:" .. name, value="@" .. name .. " " }) end
    end
    for _, f in ipairs(state.files or {}) do
      local p = tostring(f)
      if q == "" or p:lower():find(q, 1, true) then table.insert(sug, { kind="file", label="@file:" .. p, value="@" .. p .. " " }) end
    end
    for _, s in ipairs(state.sessions or {}) do
      local title = tostring(s.title or s.id)
      if q == "" or title:lower():find(q, 1, true) then table.insert(sug, { kind="session", label="@session:" .. short(title,40), value="@session:" .. s.id .. " " }) end
    end
    return sug, "at"
  end
  -- slash command
  local sl = text:match("^/([%w%-:]*)$")
  if sl ~= nil then
    local q = sl:lower()
    local builtins = {
      {name="new", desc="New chat session"},
      {name="refresh", desc="Refresh sessions/providers"},
      {name="model", desc="Focus model selector"},
      {name="clear", desc="Clear composer"},
    }
    for _, c in ipairs(builtins) do
      if q == "" or c.name:lower():find(q,1,true) then table.insert(sug, {kind="slash", label="/"..c.name.." - "..c.desc, value="/"..c.name.." "}) end
    end
    for _, c in ipairs(state.commands or {}) do
      local name = tostring(c.name or c.id or "")
      if name ~= "" and (q == "" or name:lower():find(q,1,true)) then
        table.insert(sug, {kind="slash", label="/"..name.." - "..short(tostring(c.description or ""),40), value="/"..name.." "})
      end
    end
    return sug, "slash"
  end
  return sug, ""
end

local function apply_suggestion(s)
  if not s then return end
  if s.kind == "slash" and (s.value == "/new " or s.value == "/new") then
    state.composer.text = ""
    create_new_session()
    return
  elseif s.kind == "slash" and s.value == "/refresh " then
    state.composer.text = ""
    refresh_sessions(); refresh_providers(); refresh_skills(); refresh_commands(); refresh_statuses()
    return
  elseif s.kind == "slash" and s.value == "/clear " then
    state.composer.text = ""
    return
  end
  state.composer.text = s.value
end

local function filtered_models(query)
  local q = (query or ""):lower()
  local items = {}
  for _, m in ipairs(state.model_items or {}) do
    local hay = (m.label .. " " .. m.providerID .. " " .. m.modelID):lower()
    if q == "" or hay:find(q, 1, true) then table.insert(items, m) end
  end
  return items
end

local function render_composer(panel)
  panel:divider()
  panel:title({ text = "Prompt", badge = state.active and short(state.active, 8) or "no session" })
  local status = "disconnected"
  if state.connected then status = "connected" end
  panel:label({ text = "Server: " .. BASE .. " (" .. status .. ")", style = "muted" })
  if state.last_error then panel:label({ text = "Error: " .. short(state.last_error, 120), style = "danger" }) end

  -- Provider/model selectors
  local provider_options = { { id = "", label = "(provider)" } }
  for _, p in ipairs(state.provider_items or {}) do table.insert(provider_options, { id = p.id, label = p.label }) end
  panel:dropdown({
    label = "Provider",
    options = provider_options,
    value = state.composer.providerID,
    on_change = function(id)
      state.composer.providerID = id
      -- pick default/first model for provider
      local def = state.defaults[id]
      local picked = nil
      for _, m in ipairs(state.model_items or {}) do
        if m.providerID == id then
          if not picked then picked = m end
          if def and m.modelID == def then picked = m break end
        end
      end
      if picked then state.composer.modelID = picked.modelID end
      panel:redraw()
    end,
  })

  local model_options = { { id = "", label = "(model)" } }
  for _, m in ipairs(filtered_models("")) do
    if state.composer.providerID == "" or m.providerID == state.composer.providerID then
      table.insert(model_options, { id = m.modelID, label = m.label })
    end
  end
  panel:dropdown({
    label = "Model",
    options = model_options,
    value = state.composer.modelID,
    on_change = function(id)
      state.composer.modelID = id
      -- ensure provider matches
      for _, m in ipairs(state.model_items or {}) do
        if m.modelID == id and (state.composer.providerID == "" or m.providerID == state.composer.providerID) then
          state.composer.providerID = m.providerID
          break
        end
      end
      panel:redraw()
    end,
  })

  -- Reasoning/variant
  if model_supports_reasoning() then
    local m = current_model()
    local vopts = { { id = "", label = "(reasoning: default)" } }
    if m and type(m.variants) == "table" then
      for k, _ in pairs(m.variants) do table.insert(vopts, { id = tostring(k), label = "reasoning: " .. tostring(k) }) end
      table.sort(vopts, function(a,b) return a.label < b.label end)
    else
      table.insert(vopts, { id = "low", label = "reasoning: low" })
      table.insert(vopts, { id = "medium", label = "reasoning: medium" })
      table.insert(vopts, { id = "high", label = "reasoning: high" })
    end
    panel:dropdown({
      label = "Reasoning",
      options = vopts,
      value = state.composer.variant,
      on_change = function(id) state.composer.variant = id; panel:redraw() end,
    })
  end

  -- Attachment
  panel:hstack({ gap = 1, render = function(p)
    p:button({ label = "Attach file", on_click = function()
      -- attach by prompting through a simple path input state
      state.composer._attach_mode = not state.composer._attach_mode
      panel:redraw()
    end })
    p:button({ label = "Clear attach", on_click = function() state.composer.attach = {}; panel:redraw() end })
  end })
  if state.composer._attach_mode then
    panel:input({
      placeholder = "Path to attach (image/doc)...",
      prefix = "@ ",
      on_submit = function(text)
        local path = tostring(text or "")
        if path ~= "" then
          local mime = "application/octet-stream"
          local lower = path:lower()
          if lower:match("%.png$") then mime = "image/png"
          elseif lower:match("%.jpg$") or lower:match("%.jpeg$") then mime = "image/jpeg"
          elseif lower:match("%.gif$") then mime = "image/gif"
          elseif lower:match("%.webp$") then mime = "image/webp"
          elseif lower:match("%.pdf$") then mime = "application/pdf"
          elseif lower:match("%.txt$") or lower:match("%.md$") then mime = "text/plain"
          end
          local url = path
          if not path:match("^https?://") and not path:match("^data:") then
            -- read local file as data url for images/text when possible
            local ok, content = pcall(fs.read, path)
            if ok and content then
              -- simple base64 isn't available; fall back to file:// url
              url = "file://" .. path
            else
              url = "file://" .. path
            end
          end
          table.insert(state.composer.attach, { mime = mime, url = url, filename = path:match("([^/]+)$") or path })
          log("attached " .. path)
        end
        state.composer._attach_mode = false
        panel:redraw()
      end,
    })
  end
  if #(state.composer.attach or {}) > 0 then
    local names = {}
    for _, a in ipairs(state.composer.attach) do table.insert(names, a.filename or a.url) end
    panel:label({ text = "Attachments: " .. table.concat(names, ", "), style = "muted" })
  end

  -- Prompt input (single-line: Enter submits reliably via on_submit; Send button is fallback)
  panel:input({
    value = state.composer.text,
    placeholder = "Message... (@skills/files/sessions, /commands, Enter=send, Tab=complete)",
    on_change = function(text)
      state.composer.text = text
      local sugs, kind = compute_suggestions()
      local prev_kind = state.composer._sug_kind or ""
      local prev_n = #(state.composer._suggestions or {})
      state.composer._suggestions = sugs
      state.composer._sug_kind = kind
      -- Redraw only when suggestion context changes (avoids redraw on every plain keystroke).
      if kind ~= "" or prev_kind ~= "" or prev_n ~= #sugs then
        panel:redraw()
      end
    end,
    on_submit = function(text)
      state.composer.text = text
      send_prompt()
      panel:redraw()
    end,
  })

  local sugs = state.composer._suggestions or {}
  if #sugs > 0 then
    panel:label({ text = "Suggestions (Tab to accept first, or click):", style = "muted" })
    local items = {}
    local limit = math.min(#sugs, 8)
    for i = 1, limit do
      local s = sugs[i]
      table.insert(items, { id = tostring(i), label = s.label })
    end
    panel:list({
      items = items,
      on_select = function(node)
        local idx = tonumber(node.id)
        if idx and sugs[idx] then apply_suggestion(sugs[idx]); panel:redraw() end
      end,
    })
  end

  panel:hstack({ gap = 1, render = function(p)
    p:button({ label = "&Send", on_click = function() send_prompt(); panel:redraw() end })
    p:button({ label = "&New chat", on_click = function() create_new_session(); panel:redraw() end })
    p:button({ label = "&Refresh", on_click = function()
      refresh_sessions(true); refresh_statuses(); refresh_providers(); refresh_skills(); refresh_commands();
      if state.active then refresh_messages(state.active, true) end
      panel:redraw()
    end })
  end })
end


local function msg_role(msg)
  local info = msg.info or {}
  return info.role or msg.role or msg.type or "?"
end

local function msg_parts(msg)
  if type(msg.parts) == "table" then return msg.parts end
  if type(msg.content) == "table" then return msg.content end
  if type(msg.content) == "string" and msg.content ~= "" then return { { type = "text", text = msg.content } } end
  return {}
end

function render_chat_tab(panel, sessionID)
  state._chat_panels = state._chat_panels or {}
  state._chat_panels[sessionID] = panel
  state.active = sessionID
  local s = nil
  for _, it in ipairs(state.sessions) do if it.id == sessionID then s = it break end end
  local title = (s and (s.title or s.slug)) or sessionID
  panel:title({ text = "Chat: " .. title, badge = session_status(sessionID) })

  local msgs = state.messages[sessionID] or {}
  if #msgs == 0 then
    panel:label({ text = "No messages yet. Use the composer below to start.", style = "muted" })
  end

  local total = #msgs
  local start_idx = 1
  local limit = 60
  if total > limit then start_idx = total - limit + 1 end
  if start_idx > 1 then
    panel:label({ text = "(showing last " .. tostring(total - start_idx + 1) .. " of " .. tostring(total) .. " messages)", style = "muted" })
  end

  for i = start_idx, total do
    local msg = msgs[i]
    local info = msg.info or msg
    local role = msg_role(msg)
    local who = role
    if role == "assistant" then
      local agent = info.agent or msg.agent
      local model = info.modelID or msg.modelID or (type(msg.model) == "table" and msg.model.id) or msg.model
      who = "assistant" .. (agent and (" [" .. tostring(agent) .. "]") or "") .. (model and (" (" .. tostring(model) .. ")") or "")
    elseif role == "user" then
      who = "you"
    elseif role == "system" then
      who = "system"
    end
    panel:divider()
    panel:label({ text = who, style = (role == "user") and "default" or "muted" })
    local parts = msg_parts(msg)
    for _, p in ipairs(parts) do
      if type(p) == "table" then render_part(panel, p, sessionID, 0)
      elseif type(p) == "string" then panel:label({ text = p }) end
    end
    local err = info.error or msg.error
    if err then
      local em = (type(err) == "table" and ((err.data and err.data.message) or err.name)) or tostring(err)
      panel:label({ text = "error: " .. short(tostring(em), 200), style = "danger" })
    end
  end

  render_composer(panel)
end

local function render_sidebar(panel)
  state._sidebar_panel = panel
  panel:title({ text = "OpenCode Chat", badge = state.connected and "on" or "off" })
  panel:label({ text = "Server: " .. short(BASE, 40), style = "muted" })

  panel:hstack({ gap = 1, render = function(p)
    p:button({ label = "&New", on_click = function() create_new_session(); panel:redraw() end })
    p:button({ label = "&Refresh", on_click = function()
      refresh_sessions(true); refresh_statuses(); refresh_providers(); refresh_skills(); refresh_commands()
      if state.active then refresh_messages(state.active, true) end
      panel:redraw()
    end })
  end })

  panel:label({ text = "Sessions (" .. tostring(#state.sessions) .. ")", style = "muted" })

  local items = {}
  for _, s in ipairs(state.sessions) do
    if not s.parentID then
      local children = {}
      for _, c in ipairs(state.sessions) do
        if c.parentID == s.id then
          table.insert(children, { id = c.id, label = session_label(c), badge = session_status(c) })
        end
      end
      table.insert(items, {
        id = s.id,
        label = session_label(s),
        badge = session_status(s),
        expandable = #children > 0,
        expanded = (#children > 0),
        children = children,
      })
    end
  end

  if #items == 0 then
    panel:label({ text = "(no sessions) - click New", style = "muted" })
  else
    panel:tree({
      items = items,
      indent = 2,
      active = state.active,
      on_select = function(node)
        if node and node.id then open_session(node.id); panel:redraw() end
      end,
      on_command = function(command, node)
        if command == "open" and node and node.id then open_session(node.id); panel:redraw() end
      end,
      node_menu = {
        { label = "Open", command = "open" },
      },
    })
  end

  panel:divider()
  panel:label({ text = "Model: " .. short((state.composer.providerID ~= "" and (state.composer.providerID .. "/" .. state.composer.modelID) or "(auto)"), 45), style = "muted" })
  panel:label({ text = "Tip: @skills @files @sessions, /commands, Tab completes, Enter sends", style = "muted" })
end

-- Polling: cheap state-file reload only (no sync HTTP on UI thread).
ttt.set_interval(state.poll_ms, function()
  local ok, err = pcall(function()
    refresh_sessions() -- throttled mtime/size guard inside load_state_file
    if not state.active then
      local auto_id = env("OC_AUTO_OPEN_ID", "")
      if auto_id ~= "" then
        for _, ss in ipairs(state.sessions) do if ss.id == auto_id then open_session(auto_id); break end end
      elseif env("OC_AUTO_OPEN","") == "1" and #state.sessions > 0 then
        open_session(state.sessions[1].id)
      end
    end
    if state._dirty then
      state._dirty = false
      local p = state._sidebar_panel
      if p and p.redraw then pcall(function() p:redraw() end) end
      local cps = state._chat_panels
      local cp = cps and state.active and cps[state.active]
      if cp and cp.redraw then pcall(function() cp:redraw() end) end
    end
  end)
  if not ok then state.last_error = tostring(err) end
end)

-- Initial load: deferred to avoid blocking UI thread during plugin init (state-file/bridge reads are sync).
ttt.set_timeout(100, function()
  local ok, err = pcall(function()
    refresh_sessions(true)
  end)
  if not ok then logerr("init: " .. tostring(err)) end

  local auto_id = env("OC_AUTO_OPEN_ID", "")
  if auto_id ~= "" then
    local found = false
    for _, ss in ipairs(state.sessions) do if ss.id == auto_id then found = true break end end
    if found then open_session(auto_id) end
  elseif env("OC_AUTO_OPEN", "") == "1" and #state.sessions > 0 then
    open_session(state.sessions[1].id)
  end
end)

ttt.register({
  sidebar = {
    title = "OpenCode",
    icon = { plain = "O", nerd = "\239\132\161" },
    render = function(panel) render_sidebar(panel) end,
    on_event = function(event)
      -- Tab accepts suggestion
      if event and event.type == "key" and event.key == "tab" then
        local sugs = state.composer._suggestions or {}
        if #sugs > 0 then apply_suggestion(sugs[1]); return true end
      end
      return false
    end,
  },
  bottom = {
    title = "OC Chat",
    render = function(panel)
      panel:label("connected=" .. tostring(state.connected) .. " active=" .. tostring(state.active or "nil") .. " sessions=" .. tostring(#(state.sessions or {})))
      panel:label("last_error=" .. tostring(state.last_error or "nil"))
      panel:label("base=" .. BASE .. " bridge=" .. BRIDGE)
    end,
  },
  commands = {
    { id = "opencode_chat.new", title = "OpenCode Chat: New Session", handler = function() create_new_session() end },
    { id = "opencode_chat.refresh", title = "OpenCode Chat: Refresh", handler = function()
      refresh_sessions(true); refresh_statuses(); refresh_providers(); refresh_skills(); refresh_commands()
      if state.active then refresh_messages(state.active, true) end
    end },
    { id = "opencode_chat.open", title = "OpenCode Chat: Open Active Session Tab", handler = function()
      if state.active then ensure_session_tab(state.active) else logerr("no active session") end
    end },
    { id = "opencode_chat.send", title = "OpenCode Chat: Send Prompt", handler = function() send_prompt() end },
  },
  keybindings = {
    { key = "ctrl+k o", command = "opencode_chat.open" },
    { key = "ctrl+k n", command = "opencode_chat.new" },
    { key = "ctrl+k s", command = "opencode_chat.send" },
  },
})

log("loaded. server=" .. BASE .. " (0-click: OPENCODE_URL env or default 127.0.0.1:4096)")
