-- Luacheck config for TTT Lua plugin (Lua 5.1 sandbox)
std = "lua51"

globals = {
  "ttt",
}

read_globals = {
  "json",
  "fs",
  "sys",
  "net",
}

-- TTT plugin globals/modules are provided by sandbox require/runtime.
ignore = {
  "211/_.*", -- unused local prefixed with _
  "212/_.*", -- unused arg prefixed with _
}

max_line_length = 160
max_cyclomatic_complexity = 20
