require("hs.ipc")

-- Keep unrelated hotkeys working if a module fails to load or start.
local log = hs.logger.new("init")
local started = {}
local function stop(module)
    local ok, err = pcall(module.stop)
    if not ok then log.e(tostring(err)) end
end

hs.shutdownCallback = function()
    for i = #started, 1, -1 do stop(started[i]) end
end

local function start(name, ...)
    local module
    local ok, err = xpcall(function(...)
        module = require(name)
        module.start(...)
    end, debug.traceback, ...)
    if not ok then
        log.e(name .. ": " .. err)
        if module then stop(module) end
        return nil
    end
    table.insert(started, module)
    return module
end

start("rex.picker")
rift = start("rift") -- Also called from Rift's keybindings via hs.ipc.
if rift then start("rex.summon", rift) end
start("edit-popup")
start("scroll")
start("hints")
