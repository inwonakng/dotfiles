local Desktop = require("wm.desktop")
local Placement = require("wm.placement")
local rules = require("wm.rules")
require("hs.fs") -- Rex looks up pi-console from a coroutine.
local jobs = require("window-jobs")
local Indicator = require("rift.indicator")
local Picker = require("rift.picker")
local log = hs.logger.new("wm", "info")
local M = {}
local desktop, windows, keys
local filter, refresh, screenWatcher, indicator, picker
local resolving, guard

local function focused()
    local win = hs.window.focusedWindow()
    return win and windows[win:id()]
end

local function current()
    return desktop.active.space
end

local function render()
    Placement.apply(desktop, windows)
    local labels = {}
    for i, display in ipairs(desktop.displays) do
        labels[i] = { name = display.name, workspace = display.space.name, mode = "scrolling" }
    end
    indicator:update(labels)
end

local function activate(item)
    if not item then
        -- An empty workspace must not send keystrokes to a parked window.
        hs.focus()
        return
    end
    local win = item.window
    local app = win:application()
    if not app then return end
    if item.floating then
        for i = #item.workspace.recent, 2, -1 do
            local other = item.workspace.recent[i]
            if other.floating then other.window:raise() end
        end
    end
    win:becomeMain()
    app:setFrontmost(false)
    win:raise()
end

local function selectItem(item)
    if item then
        desktop:show(item.workspace)
        item.workspace:select(item)
    end
    render()
    activate(item)
end

local function switch(space, follow)
    if not space then return end
    local item = current().recent[1]
    if follow and item and item.workspace ~= space then space:add(item, true) end
    desktop:show(space)
    selectItem(space.recent[1])
end

local function track(win, summoned)
    local id, app = win:id(), win:application()
    if not id or not app or not win:isStandard() then return end
    local bundle = app:bundleID()
    -- Rex creates a generic window before it has a title. Let resolve identify
    -- the exact AX window before admitting it, so it never becomes a column.
    if resolving and not summoned and bundle == "com.superlogical.rex" then return end
    local name, floating = rules(bundle, app:name(), win:title() or "")
    local item = { id = id, window = win, bundle = bundle, appName = app:name(), pid = app:pid(),
        original = win:frame(), floating = summoned or floating }
    windows[id] = item
    if not summoned then
        local space = desktop.spaces[name]
        if not space then
            local screen = win:screen()
            local uuid = screen and screen:getUUID()
            for _, display in ipairs(desktop.displays) do
                if display.id == uuid then space = display.space; break end
            end
        end
        space = space or current()
        space:add(item, false)
    end
    return item
end

-- Coalesce filter callbacks. Read actual focus once, rather than replaying
-- intermediate AX focus notifications after a shortcut has already finished.
local function reconcile()
    local present = {}
    local before = current().recent[1]
    for _, win in ipairs(filter:getWindows()) do
        local id = win:id()
        if id then
            present[id] = true
            if not windows[id] then track(win, false) end
            if windows[id] then windows[id].awaitingFilter = nil end
        end
    end
    for id, item in pairs(windows) do
        -- Rex can hand us the AX window before the filter sees its creation.
        if not present[id] and not (item.awaitingFilter and item.window:isVisible()) then
            if item.workspace then item.workspace:remove(item) end
            windows[id] = nil
            Placement.release(item)
        end
    end
    local item = focused()
    if before and not windows[before.id] and current().recent[1] then
        selectItem(current().recent[1])
        return
    end
    if item then
        -- A native app switch can reveal a parked window too.
        if not item.workspace then current():add(item, true) end
        desktop:show(item.workspace)
        item.workspace:select(item)
    end
    render()
end

local function updateScreens()
    local screens = {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        table.insert(screens, { id = screen:getUUID(), name = screen:name(),
            area = screen:frame(), full = screen:fullFrame() })
    end
    if #screens == 0 then return end
    desktop:update(screens, hs.screen.mainScreen():getUUID())
    for _, item in pairs(windows) do item.placed = nil end
    if picker then picker:cancel("screen-changed") end
    if filter then reconcile() end
end

local function pickerEntries(all, done)
    local entries = {}
    local function add(space)
        for _, item in ipairs(space.recent) do
            local size = item.window:size()
            table.insert(entries, { item = item, workspaceName = all and space.name or nil,
                icon = item.bundle and hs.image.imageFromAppBundle(item.bundle),
                window = { window_server_id = item.id, app_name = item.appName,
                    title = item.window:title(), frame = { size = { width = size.w, height = size.h } } } })
        end
    end
    add(current())
    if all then
        for name in Desktop.names:gmatch(".") do
            local space = desktop.spaces[name]
            if space ~= current() then add(space) end
        end
    end
    done({ entries = entries, name = current().name, firstIsFocused = entries[1] and entries[1].item == focused() })
end

local function finder()
    local first = current().recent[1]
    local hide = first and first.bundle == "com.apple.finder"
    for _, item in ipairs(current().recent) do
        if (item.bundle == "com.apple.finder") ~= hide then return selectItem(item) end
    end
    if not hide then
        jobs.enqueue(function()
            jobs.run("/usr/bin/osascript", { "-e", 'tell application "Finder" to make new Finder window',
                "-e", 'tell application "Finder" to activate' }, false, false)
        end)
    end
end

local function bindKeys()
    local function bind(mods, key, action)
        local hotkey = hs.hotkey.bind(mods, key, function() action(current(), current().recent[1]) end)
        if hotkey then table.insert(keys, hotkey) else log.w("Cannot bind " .. key) end
    end
    local alt, shift, ctrl = { "alt" }, { "alt", "shift" }, { "alt", "ctrl" }
    for name in Desktop.names:gmatch(".") do
        bind(alt, name:lower(), function() switch(desktop.spaces[name]) end)
        bind(shift, name:lower(), function() switch(desktop.spaces[name], true) end)
    end
    bind(alt, "tab", function() switch(desktop.active.previous) end)
    for key, step in pairs({ ["["] = -1, ["]"] = 1 }) do
        bind(alt, key, function() desktop:step(step); selectItem(current().recent[1]) end)
    end
    for key, vector in pairs({ h = {-1, 0}, j = {0, 1}, k = {0, -1}, l = {1, 0} }) do
        local dx, dy = table.unpack(vector)
        bind(alt, key, function(space, item)
            local nextItem = item and space:neighbor(item, dx, dy)
            if nextItem then selectItem(nextItem) end
        end)
        bind(shift, key, function(space, item)
            if item then space:move(item, dx, dy); render() end
        end)
        if dx ~= 0 then
            bind(ctrl, key, function(space, item)
                if item then space:join(item, dx); render() end
            end)
        end
    end
    bind(ctrl, "e", function(space, item)
        if item and item.column and #item.column > 1 then space:move(item, 1, 0); render() end
    end)
    bind(alt, "e", finder)
    bind(alt, "f", function(space, item)
        local target = item and space:latest(not item.floating)
        if target then selectItem(target) end
    end)
    bind(shift, "f", function(space, item)
        if not item then return end
        item.summoned = nil
        space:toggleFloat(item)
        selectItem(item)
    end)
    bind(alt, "z", function(_, item)
        if item then item.zoom = not item.zoom; render() end
    end)
    for key, delta in pairs({ ["="] = 0.05, ["-"] = -0.05 }) do
        bind(shift, key, function(_, item)
            local column = item and item.column
            if not column then return end
            column.width = math.min(0.9, math.max(0.3, column.width + delta))
            render()
        end)
    end
end

local function park(item)
    local space = item.workspace
    if not space then return end
    local restore = focused() == item and space == current()
    space:remove(item)
    if restore then selectItem(space.recent[1]) else render() end
end

local function summon(target, resolve, popupSize, uninterrupted)
    local origin, space = focused(), current()
    local floats = {}
    for id, item in pairs(windows) do
        if item.floating then floats[id] = item.pid end
    end
    local win, configure = resolve(target, jobs.run, jobs.sleep, uninterrupted, floats)
    local id = assert(win:id(), "Rex window closed")
    local item = windows[id]
    if item and item == origin and not popupSize and uninterrupted() then
        park(item)
        return
    end
    if not uninterrupted() or current() ~= space then return end
    if not item and configure then
        item = assert(track(win, true), "Cannot register Rex window")
        item.awaitingFilter = true
    end
    assert(item and item.floating and item.pid == win:application():pid(), "Rex float unavailable")
    item.summoned, item.popupSize, item.zoom = true, popupSize, nil
    space:add(item, true)
    selectItem(item)
    local function ensureFocus()
        local deadline = hs.timer.absoluteTime() + 1e9
        while uninterrupted() and item.workspace == current() do
            if focused() == item then return true end
            if hs.timer.absoluteTime() >= deadline then error("Cannot focus Rex float") end
            jobs.sleep(0.02)
        end
        return false
    end
    if not ensureFocus() then return end
    if configure then configure(ensureFocus) end
    return win
end

function M.summon(target, resolve, popupSize, finished)
    jobs.enqueue(function()
        local interrupted = false
        local types = hs.eventtap.event.types
        guard = hs.eventtap.new({ types.keyDown, types.leftMouseDown, types.rightMouseDown,
            types.otherMouseDown }, function() interrupted = true; return false end):start()
        resolving = true
        local ok, result = pcall(function()
            assert(guard:isEnabled(), "Cannot monitor input")
            return summon(target, resolve, popupSize, function() return not interrupted end)
        end)
        resolving = false
        guard:stop()
        guard = nil
        refresh:start()
        if finished then
            if ok then finished(nil, result) else finished(result) end
        elseif not ok then
            log.e(tostring(result))
            hs.alert.show("Cannot summon " .. target .. ": " .. tostring(result):sub(1, 100))
        end
    end)
end

function M.parkPopup(win, valid, finished)
    jobs.enqueue(function()
        local item = windows[win:id()]
        if item and item.floating and valid() then park(item) end
        finished()
    end)
end

function M.start()
    assert(#hs.application.applicationsForBundleID("git.acsandmann.rift") == 0, "Stop Rift before starting wm")
    desktop, windows, keys = Desktop.new(), {}, {}
    jobs.start(log)
    indicator = Indicator.new()
    updateScreens()
    bindKeys()
    picker = Picker.new(pickerEntries, function(entry)
        local item = entry.item
        if windows[item.id] == item and item.workspace then selectItem(item) end
    end)
    picker:start()
    refresh = hs.timer.delayed.new(0.02, reconcile)
    local wf = hs.window.filter
    filter = wf.new(false):setDefaultFilter({ visible = true, fullscreen = false,
        currentSpace = true, allowRoles = "AXStandardWindow" })
    filter:subscribe({ wf.windowAllowed, wf.windowRejected, wf.windowFocused }, function() refresh:start() end)
    filter:subscribe(wf.windowMoved, function(win)
        local item = windows[win:id()]
        if item and item.placed and item.placed.w and item.floating and not item.zoom and not item.summoned then
            item.floatFrame = win:frame()
            item.placed = item.floatFrame
        end
    end)
    screenWatcher = hs.screen.watcher.new(updateScreens):start()
    reconcile()
end

function M.stop()
    if not desktop then return end
    if guard then guard:stop() end
    jobs.stop()
    if screenWatcher then screenWatcher:stop() end
    if filter then filter:delete() end
    if refresh then refresh:stop() end
    for _, key in ipairs(keys) do key:delete() end
    if picker then picker:stop() end
    if indicator then indicator:delete() end
    for _, item in pairs(windows) do
        local ok, err = pcall(Placement.release, item)
        if not ok then log.w(tostring(err)) end
    end
    desktop = nil
end

return M
