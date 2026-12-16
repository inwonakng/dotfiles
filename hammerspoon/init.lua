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

-- Opt in after stopping Rift: hs.settings.set("localWM", true); hs.reload()
if hs.settings.get("localWM") then
    wm = start("wm")
    if not wm then hs.alert.show("Window manager failed to start. Check the Hammerspoon console.") end
else
    rift = start("rift") -- Also called from Rift's keybindings via hs.ipc.
end
local controller = wm or rift
if controller then
    start("rex.summon", controller)
    start("edit-popup", controller)
end
start("scroll")
start("hints")
