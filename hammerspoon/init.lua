require("hs.ipc")

-- Keep unrelated hotkeys working if a module fails to load or start.
local log = hs.logger.new("init")
local started = {}
local reloadKey = "configReloadRequested"
hs.hotkey.bind({ "alt", "ctrl", "shift" }, "r", function()
    hs.settings.set(reloadKey, os.time())
    hs.reload()
end)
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

wm = start("wm")
if wm then
    start("rex.summon", wm)
    start("edit-popup", wm)
else
    hs.alert.show("Window manager failed to start. Check the Hammerspoon console.")
end
start("scroll")
start("hints")

local requested = hs.settings.get(reloadKey)
if requested then
    hs.settings.clear(reloadKey)
    if wm and os.time() - requested < 15 then
        require("overlay").notice("✓  Hammerspoon reloaded")
    end
end
