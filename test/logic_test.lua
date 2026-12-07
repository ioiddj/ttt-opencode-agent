-- Unit tests for the pure helpers in init.lua.
-- Extracts the functions from the real source so the tests cannot silently
-- drift into testing a copy.
-- Run: lua test/logic_test.lua
local here = arg[0]:gsub("[^/\\]*$", "")
local src = assert(io.open(here .. "../init.lua")):read("*a")
local load_chunk = load or loadstring

local function slice(startpat, endpat)
  local a = assert(src:find(startpat, 1, true), "missing " .. startpat)
  local b = assert(src:find(endpat, a, true), "missing " .. endpat)
  return src:sub(a, b - 1)
end

local function grab(chunk, names)
  local fields = {}
  for _, n in ipairs(names) do fields[#fields + 1] = n .. "=" .. n end
  local fn = assert(load_chunk(chunk .. "\nreturn {" .. table.concat(fields, ",") .. "}"))
  return fn()
end

local completion = grab(
  slice("local function strip_fence", "local function proposal_lines"),
  { "usable_completion" })
local proposal = grab(
  slice("local function proposal_lines", "local function preview_and_apply"),
  { "proposal_lines" })

local passed, failed = 0, 0
local function check(name, cond)
  if cond then passed = passed + 1 else failed = failed + 1; print("FAIL " .. name) end
end

-- Whitespace-only completions are never shown.
check("spaces rejected", completion.usable_completion("   ") == nil)
check("newline rejected", completion.usable_completion("\nlocal x = 1") == nil)
check("tab rejected", completion.usable_completion("\t") == nil)
check("empty rejected", completion.usable_completion("") == nil)
-- Real completions survive, fence and all.
local body, first = completion.usable_completion("```lua\nreturn 1\n```")
check("fenced text kept", body == "return 1" and first == "return 1")
local b2, f2 = completion.usable_completion("local x = 1\nprint(x)")
check("plain text kept", b2 == "local x = 1\nprint(x)" and f2 == "local x = 1")

-- Proposal normalisation: CRLF stripped, trailing newline dropped.
local p1 = proposal.proposal_lines("a\r\nb\r\n")
check("crlf stripped", #p1 == 2 and p1[1] == "a" and p1[2] == "b")
check("empty proposal", #proposal.proposal_lines("") == 0)
check("no trailing blank", #proposal.proposal_lines("x\n") == 1)

print(string.format("logic: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
