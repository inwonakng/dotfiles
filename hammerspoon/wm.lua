local Desktop = require("wm.desktop")
local Bsp = require("wm.bsp")
local Layout = require("wm.layout")
local Placement = require("wm.placement")
local rules = require("wm.rules")
local Rex = require("rex.summon")
require("hs.fs") -- Rex looks up pi-console from a coroutine.
local jobs = require("window-jobs")
local Indicator = require("rift.indicator")
local Picker = require("rift.picker")
local log = hs.logger.new("wm", "info")
local M = {}
local desktop, windows, keys
local filter, refresh, screenWatcher, indicator, picker
local resolving, guard
local pending = {}
local savedKey, layoutKey = "localWM.rexSummons", "localWM.layout"
local saved, layout, checkpoint
local debugging = false

local function matchRules(bundle, app, title)
    local result = { floating = false, matches = {} }
    for index, rule in ipairs(rules) do
        if (not rule.bundle or rule.bundle == bundle) and (not rule.app or rule.app == app)
            and (not rule.title or title:find(rule.title)) then
            table.insert(result.matches, index)
            if rule.workspace then result.workspace = rule.workspace end
            if rule.floating ~= nil then result.floating = rule.floating end
        end
    end
    return result
end

local function focused()
    local win = hs.window.focusedWindow()
    return win and windows[win:id()]
end

local function current()
    return desktop.active.space
end

local function saveLayout()
    -- Parked Rex windows have no workspace, so keep their identities separately.
    local records = {}
    for _, item in pairs(windows) do
        if item.summoned then
            records[tostring(item.id)] = { id = item.id, pid = item.pid, target = item.summoned,
                workspace = item.workspace and item.workspace.name, popupSize = item.popupSize }
        end
    end
    hs.settings.set(savedKey, records)
    hs.settings.set(layoutKey, Layout.capture(desktop))
end

-- A selection is a request, not a stream of focus commands. Keep its identity
-- through Rex/Safari's delayed same-app fallback, but yield to new input.
local activation, layoutChanged
local function cancelActivation()
    if not activation then return end
    activation.input:stop()
    if activation.check then activation.check:stop() end
    activation = nil
end

local function observeFocus(observed)
    if not activation then return observed end
    local target = activation.target
    if windows[target.id] ~= target or current().recent[1] ~= target or not activation.input:isEnabled()
        or (observed and observed.pid ~= target.pid and not activation.raised[observed]) then
        cancelActivation()
        return observed
    end
    -- Both confirmations and intermediate raises belong to this request.
    -- Neither should update workspace history or initiate another render.
    return nil
end

local function expectFocus(target, raised)
    local types = hs.eventtap.event.types
    local request = { target = target, raised = raised }
    request.input = hs.eventtap.new({ types.keyDown, types.leftMouseDown, types.rightMouseDown,
        types.otherMouseDown }, function()
        if activation == request then
            cancelActivation()
            refresh:start()
        end
        return false
    end):start()
    if not request.input:isEnabled() then request.input:stop(); return end
    activation = request
    return request
end

local function settleFocus(request)
    if not request or activation ~= request then return end
    local target = request.target
    local function check(final)
        if activation ~= request then return end
        local observed = focused()
        observeFocus(observed)
        if activation ~= request then refresh:start(); return end
        -- One correction for a confirmed same-app fallback, even if it
        -- arrives late. A filter notification never renews this budget.
        if not request.corrected and observed and observed ~= target and observed.pid == target.pid then
            request.corrected = true
            log.df("Restore focus %d after fallback to %d", target.id, observed.id)
            target.window:becomeMain()
            target.window:raise()
        elseif final then
            cancelActivation()
            if target ~= observed then
                log.wf("Focus %d did not settle (observed %s)", target.id, observed and observed.id or "none")
                refresh:start()
            end
            return
        end
        request.check = hs.timer.doAfter(final and 0.1 or 0.2, function() check(true) end)
    end
    request.check = hs.timer.doAfter(0.1, function() check(false) end)
end

local resizeMode, resizing
local function finishResize(cancel)
    if not resizing then return end
    resizeMode:exit()
    hs.alert.closeSpecific(resizing.alert, 0)
    if cancel then
        for node, ratio in pairs(resizing.original) do node.ratio = ratio end
        resizing.column.width = resizing.width
    end
    resizing = nil
end

local function render(selecting)
    if resizing and (resizing.item ~= current().recent[1] or resizing.item.column ~= resizing.column) then
        finishResize()
    end
    local raised = Placement.apply(desktop, windows)
    if checkpoint then checkpoint:start() end
    if debugging then
        local focus, tile = current().recent[1], current():latest(false)
        log.i(string.format("%s:%s focus=%s tile=%s columns=%d", desktop.active.name, current().name,
            focus and focus.id or "-", tile and tile.id or "-", #current().columns))
    end
    local labels = {}
    for i, display in ipairs(desktop.displays) do
        labels[i] = { name = display.name, workspace = display.space.name, mode = display.space.mode }
    end
    indicator:update(labels)
    local target = current().recent[1]
    if activation then
        for item in pairs(raised) do activation.raised[item] = true end
    elseif not selecting and next(raised) and target then
        settleFocus(expectFocus(target, raised))
    end
    return raised
end

local function selectItem(item)
    cancelActivation()
    if item then
        desktop:show(item.workspace)
        item.workspace:select(item)
    end
    local raised = render(true)
    if not item then
        -- An empty workspace must not send keystrokes to a parked window.
        hs.focus()
        return
    end
    local observed = focused()
    if observed == item and not next(raised) then return end
    local win = item.window
    local app = win:application()
    if not app then return end
    local request = expectFocus(item, raised)
    if observed ~= item then
        log.df("Select window %d", item.id)
        win:becomeMain()
        if not observed or observed.pid ~= item.pid then app:setFrontmost(false) end
        if not raised[item] then win:raise() end
    end
    settleFocus(request)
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
    local rule = matchRules(bundle, app:name(), win:title() or "")
    local item = { id = id, window = win, bundle = bundle, appName = app:name(), pid = app:pid(),
        original = win:frame(), floating = summoned or rule.floating, rule = rule }
    windows[id] = item
    local record = saved[tostring(id)]
    if not summoned and record then
        saved[tostring(id)] = nil
        local target = Rex.restoreTarget(win, record)
        if target then
            item.floating, item.summoned, item.popupSize = true, target, record.popupSize
            local space = desktop.spaces[record.workspace]
            if space and not Layout.restoreWindow(layout, desktop, item) then space:add(item, false) end
            return item
        end
    end
    if not summoned and not Layout.restoreWindow(layout, desktop, item) then
        local space = desktop.spaces[rule.workspace]
        local screen = (item.floating or not space) and win:screen()
        -- A rule can send a new float straight to a hidden workspace.
        if item.floating and screen then item.floatFrame, item.floatArea = item.original, screen:frame() end
        if not space then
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
local function reconcile(force)
    local present = {}
    local changed = force or layoutChanged
    layoutChanged = false
    local before = current().recent[1]
    for _, win in ipairs(filter:getWindows()) do
        local id = win:id()
        if id then
            present[id] = true
            if not windows[id] and track(win, false) then changed = true end
            if windows[id] then windows[id].awaitingFilter = nil end
        end
    end
    for id, item in pairs(windows) do
        -- Rex can hand us the AX window before the filter sees its creation.
        if not present[id] and not (item.awaitingFilter and item.window:isVisible()) then
            if item.workspace then item.workspace:remove(item) end
            windows[id] = nil
            changed = true
            if layout.windows then layout.windows[tostring(id)] = nil end
            Placement.release(item)
        end
    end
    local item = observeFocus(focused())
    if before and not windows[before.id] and current().recent[1] then
        selectItem(current().recent[1])
        return
    end
    if item and item ~= current().recent[1] then
        changed = true
        -- A native app switch can reveal a parked window too.
        if not item.workspace then current():add(item, true) end
        desktop:show(item.workspace)
        item.workspace:select(item)
    end
    if changed then render() end
end

local function updateScreens(force)
    local screens, known = {}, {}
    for _, display in ipairs(desktop.displays) do known[display.id] = display end
    local changed = force
    for _, screen in ipairs(hs.screen.allScreens()) do
        local display = { id = screen:getUUID(), name = screen:name(),
            area = screen:frame(), full = screen:fullFrame() }
        local old = known[display.id]
        if not old or old.name ~= display.name or old.area ~= display.area or old.full ~= display.full then
            changed = true
        end
        table.insert(screens, display)
    end
    if #screens == 0 or (not changed and #screens == #desktop.displays) then return end
    cancelActivation()
    desktop:update(screens, hs.screen.mainScreen():getUUID())
    for _, item in pairs(windows) do Placement.invalidate(item) end
    if picker then picker:cancel("screen-changed") end
    if filter then reconcile(true) end
end

-- Titles can arrive after the AX window. Only apply changed properties so
-- ordinary tab switches don't undo a manual move or float toggle.
local function titleChanged(win)
    local item = windows[win:id()]
    if not item or not item.workspace or item.summoned then return end
    local prev = item.rule
    local rule = matchRules(item.bundle, item.appName, win:title() or "")
    item.rule = rule
    local space = item.workspace
    if rule.workspace and rule.workspace ~= prev.workspace then space = desktop.spaces[rule.workspace] end
    if rule.floating ~= prev.floating then item.floating = rule.floating end
    if space ~= item.workspace or item.floating ~= (item.column == nil) then
        item.zoom = nil
        space:add(item, focused() == item)
        layoutChanged = true
        refresh:start()
    end
end

function M.debug(enabled)
    debugging = enabled == true
    log.setLogLevel(debugging and "debug" or "info")
    Placement.debug(debugging)
    return debugging
end

function M.reconcile()
    -- Invalidate cached placements as well as re-reading membership and screens.
    updateScreens(true)
end

function M.inspect()
    local win = hs.window.focusedWindow()
    local app = win and win:application()
    if not app then return nil end
    local item = windows[win:id()]
    local title = win:title() or ""
    return { id = win:id(), app = app:name(), bundle = app:bundleID(), title = title,
        rules = matchRules(app:bundleID(), app:name(), title), managed = item ~= nil,
        workspace = item and item.workspace and item.workspace.name, floating = item and item.floating,
        frame = tostring(win:frame()) }
end

function M.status()
    local native = focused()
    local state = { active = current().name, focused = native and native.id, debug = debugging,
        displays = {}, workspaces = {}, parked = {} }
    for i, display in ipairs(desktop.displays) do
        state.displays[i] = { name = display.name, workspace = display.space.name,
            previous = display.previous and display.previous.name, area = tostring(display.area) }
    end
    for name, space in pairs(desktop.spaces) do
        if #space.recent > 0 or desktop:displayFor(space) then
            local tile = space:latest(false)
            local summary = { mode = space.mode, bsp = space.bsp and space.bsp:capture(),
                tile = tile and tile.id, recent = {}, columns = {}, floats = {} }
            for _, item in ipairs(space.recent) do
                table.insert(summary.recent, item.id)
                if item.floating then table.insert(summary.floats, item.id) end
            end
            for i, column in ipairs(space.columns) do
                local rows = {}
                for j, item in ipairs(column) do rows[j] = item.id end
                summary.columns[i] = { width = column.width, rows = rows }
            end
            state.workspaces[name] = summary
        end
    end
    for id, item in pairs(windows) do
        if item.placement and not item.placement.target.w then table.insert(state.parked, id) end
    end
    table.sort(state.parked)
    return state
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

local function resizeColumn(column, delta)
    column.width = math.min(0.9, math.max(0.3, column.width + delta))
end

local function startResize(space, item)
    if not item or not item.column or item.zoom then return end
    local hint = space.mode == "bsp" and "H J K L expand / Shift shrink" or "H narrower / L wider"
    resizing = { item = item, column = item.column, width = item.column.width, original = {},
        alert = hs.alert.show("Resize: " .. hint .. "   Return: accept   Esc: cancel",
            { atScreenEdge = 2, textSize = 14 }, "indefinite") }
    resizeMode:enter()
end

local function bindKeys()
    local function bind(mods, key, action)
        local hotkey = hs.hotkey.bind(mods, key, function()
            finishResize()
            action(current(), current().recent[1])
        end)
        if hotkey then table.insert(keys, hotkey) else log.w("Cannot bind " .. key) end
    end
    local alt, shift, ctrl = { "alt" }, { "alt", "shift" }, { "alt", "ctrl" }
    for name in Desktop.names:gmatch(".") do
        bind(alt, name:lower(), function() switch(desktop.spaces[name]) end)
        bind(shift, name:lower(), function() switch(desktop.spaces[name], true) end)
    end
    bind(ctrl, "1", function(space) space:setMode("scrolling"); render() end)
    bind(ctrl, "2", function(space) space:setMode("bsp"); render() end)
    bind(alt, "\\", function(space, item)
        if space.mode == "bsp" and item then Bsp.rotate(item); render() end
    end)
    resizeMode = hs.hotkey.modal.new()
    resizeMode:bind({}, "return", function() finishResize() end)
    resizeMode:bind({}, "escape", function() finishResize(true); render() end)
    bind(ctrl, "r", startResize)
    bind(alt, "tab", function() switch(desktop.active.previous) end)
    for key, step in pairs({ ["["] = -1, ["]"] = 1 }) do
        bind(alt, key, function() switch(desktop:adjacent(step).space) end)
        bind(shift, key, function(_, item)
            if item and #desktop.displays > 1 then switch(desktop:adjacent(step).space, true) end
        end)
        bind(ctrl, key, function(_, item)
            if desktop:swapAdjacent(step) then selectItem(item) end
        end)
    end
    for key, vector in pairs({ h = {-1, 0}, j = {0, 1}, k = {0, -1}, l = {1, 0} }) do
        local dx, dy = table.unpack(vector)
        bind(alt, key, function(space, item)
            local nextItem = item and space:neighbor(item, dx, dy, desktop.active.area)
            if nextItem then selectItem(nextItem) end
        end)
        bind(shift, key, function(space, item)
            if item then space:move(item, dx, dy, desktop.active.area); render() end
        end)
        bind(ctrl, key, function(space, item)
            if item then space:join(item, dx, dy, desktop.active.area); render() end
        end)
        for _, shrink in ipairs({ false, true }) do
            local function adjust()
                if not resizing then return end
                if current().mode == "bsp" then
                    Bsp.resize(resizing.item, dx, dy, shrink and -0.05 or 0.05, resizing.original)
                elseif dx ~= 0 then
                    resizeColumn(resizing.column, dx * 0.05)
                end
                render()
            end
            resizeMode:bind(shrink and { "shift" } or {}, key, adjust, nil, adjust)
        end
    end
    bind(ctrl, "e", function(space, item)
        if space.mode == "scrolling" and item and item.column and #item.column > 1 then
            space:move(item, 1, 0); render()
        end
    end)
    bind(alt, "e", finder)
    bind(shift, "d", function() hs.alert.show(hs.inspect(M.inspect()), 5) end)
    bind(alt, "f", function(space, item)
        local target = item and space:latest(not item.floating)
        if target then selectItem(target) end
    end)
    bind(shift, "f", function(space, item)
        if not item then return end
        item.summoned, item.popupSize = nil, nil
        space:toggleFloat(item)
        selectItem(item)
    end)
    bind(alt, "z", function(_, item)
        if item then item.zoom = not item.zoom; render() end
    end)
    for key, delta in pairs({ ["="] = 0.05, ["-"] = -0.05 }) do
        bind(shift, key, function(space, item)
            if space.mode ~= "scrolling" or not item or not item.column then return end
            resizeColumn(item.column, delta)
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

local function summon(target, resolve, popupSize, uninterrupted, origin, space)
    if current() ~= space or focused() ~= origin then return end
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
    item.summoned, item.popupSize, item.zoom = target, popupSize, nil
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
    if configure and windows[id] == item and item.workspace == space and item.summoned == target then
        Placement.verify(item)
    end
    return win
end

function M.summon(target, resolve, popupSize, finished)
    if pending[target] then
        if finished then finished("Rex summon already in progress") end
        return
    end
    local origin, space = focused(), current()
    pending[target] = true
    jobs.enqueue(function()
        local interrupted = false
        local types = hs.eventtap.event.types
        guard = hs.eventtap.new({ types.keyDown, types.leftMouseDown, types.rightMouseDown,
            types.otherMouseDown }, function() interrupted = true; return false end):start()
        resolving = true
        local ok, result = pcall(function()
            assert(guard:isEnabled(), "Cannot monitor input")
            return summon(target, resolve, popupSize, function() return not interrupted end, origin, space)
        end)
        pending[target] = nil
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
    saved = hs.settings.get(savedKey) or {}
    layout = hs.settings.get(layoutKey) or {}
    Layout.restoreDisplays(layout, desktop)
    for index, rule in ipairs(rules) do
        local message = "Invalid wm/rules.lua entry " .. index
        assert(rule.app or rule.bundle or rule.title, message)
        assert(rule.workspace == nil or desktop.spaces[rule.workspace], message)
        assert(rule.floating == nil or type(rule.floating) == "boolean", message)
        if rule.title then assert(pcall(string.find, "", rule.title), message) end
    end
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
    filter:subscribe(wf.windowTitleChanged, titleChanged)
    filter:subscribe(wf.windowMoved, function(win)
        local item = windows[win:id()]
        if item and Placement.windowMoved(item) and checkpoint then checkpoint:start() end
    end)
    screenWatcher = hs.screen.watcher.new(updateScreens):start()
    reconcile(true)
    -- A config reload can tear down Lua before the shutdown callback completes.
    checkpoint = hs.timer.delayed.new(0.1, saveLayout)
    checkpoint:start()
end

function M.stop()
    if not desktop then return end
    finishResize()
    if resizeMode then resizeMode:delete(); resizeMode = nil end
    if checkpoint then
        checkpoint:stop()
        checkpoint = nil
        local ok, err = pcall(saveLayout)
        if not ok then log.w(tostring(err)) end
    end
    pending = {}
    cancelActivation()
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
