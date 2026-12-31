local shell = require("shell")
local fs = require("filesystem")
local path = shell.getRunningProgram and shell.getRunningProgram() or ""
local info = debug and debug.getinfo and debug.getinfo(1, "S")
local source = (info and info.source or ""):gsub("^@", "")
local cwd = shell.getWorkingDirectory()
local dir = path:match("^(.*)/start%.lua$") or source:match("^(.*)/start%.lua$")
if not dir then
    dir = fs.exists(cwd .. "/elevator_control_v2.6.1/main.lua") and cwd .. "/elevator_control_v2.6.1" or cwd
end
local main, err = loadfile(dir .. "/main.lua")
if not main then error(err, 0) end
return main({appDir = dir})
