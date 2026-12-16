-- AX notifications tell us which application to inspect. They are not the
-- inventory: a missed notification mustn't survive a fresh enumeration.
local ax = require("hs.axuielement")
local apps = require("hs.application.watcher")
local Registry = {}
Registry.__index = Registry
local log = hs.logger.new("wm.registry", "info")

local notifications = { "AXWindowCreated", "AXFocusedWindowChanged", "AXUIElementDestroyed",
    "AXWindowMiniaturized", "AXWindowDeminiaturized", "AXMoved", "AXResized", "AXTitleChanged" }

function Registry.new(items, callbacks)
    return setmetatable({ items = items, callbacks = callbacks, processes = {}, dirty = {},
        terminated = {}, moved = {}, titles = {} }, Registry)
end

local function stopProcess(process)
    if process.observer then process.observer:stop():callback(nil) end
    if process.retry then process.retry:stop() end
end

function Registry:request(pid)
    if pid then self.dirty[pid] = true else self.full = true end
    self.callbacks.refresh()
end

-- Launch and window creation notifications can precede the first readable
-- AX attributes. Keep retries local to the affected application.
function Registry:retry(process)
    if process.retry or process.attempts >= 3 then return end
    process.attempts = process.attempts + 1
    process.retry = hs.timer.doAfter(0.1 * 2 ^ (process.attempts - 1), function()
        process.retry = nil
        self:request(process.pid)
    end)
end

function Registry:observe(process)
    local pid = process.pid
    local observer = ax.observer.new(pid)
    observer:callback(function(_, element, event)
        if self.processes[pid] ~= process then return end
        if event == "AXUIElementDestroyed" then
            for _, item in pairs(self.items) do
                if item.pid == pid and item.element == element then item.destroyed = true end
            end
        elseif event == "AXMoved" or event == "AXResized" or event == "AXTitleChanged" then
            local win = element:asHSWindow()
            local id = win and win:id()
            if not id then return end
            if event == "AXTitleChanged" then self.titles[id] = true else self.moved[id] = true end
            local item = self.items[id]
            if item and (event ~= "AXResized" or item.window:isFullScreen() == (item.inactive == "fullscreen")) then
                self.callbacks.refresh()
                return
            end
        end
        self:request(pid)
    end)
    for _, event in ipairs(notifications) do
        local ok, err = pcall(observer.addWatcher, observer, process.element, event)
        if not ok then log.df("%d %s: %s", pid, event, tostring(err)) end
    end
    process.observer = observer:start()
end

local function inactiveReason(element, id, hidden, active)
    if hidden then return "hidden" end
    local minimized, minError = element:attributeValue("AXMinimized")
    if minimized then return "minimized" end
    local fullscreen, fullError = element:attributeValue("AXFullScreen")
    if fullscreen then return "fullscreen" end
    if minError == "Messaging failed" or fullError == "Messaging failed" then return "unknown" end
    local spaces = hs.spaces.windowSpaces(id)
    if not spaces or not spaces[1] or not next(active) then return "unknown" end
    for _, space in ipairs(spaces) do if active[space] then return nil end end
    return "space"
end

function Registry:drop(item)
    self.items[item.id] = nil
    self.callbacks.removed(item)
end

function Registry:scan(process, active)
    local element, pid = process.element, process.pid
    local list = element:attributeValue("AXWindows")
    if not list then
        if process.observer or process.app:kind() == 1 then self:retry(process) end
        return false
    end
    if not process.observer then
        local ok, err = pcall(self.observe, self, process)
        if not ok then log.wf("Cannot observe %d: %s", pid, tostring(err)) end
    end
    local hidden = process.app:isHidden()
    local seen, changed, incomplete = {}, false, not process.observer
    local function update(item, native)
        item.missing, item.destroyed = nil, nil
        local reason = inactiveReason(native, item.id, hidden, active)
        if reason == "unknown" then incomplete = true; return end
        if reason ~= item.inactive then
            item.inactive = reason
            self.callbacks.invalidate(item)
            changed = true
        end
    end
    for _, native in ipairs(list) do
        local win = native:asHSWindow()
        local id = win and win:id()
        if id and win:isStandard() then
            seen[id] = true
            local item = self.items[id]
            if item and item.pid ~= pid then self:drop(item); item = nil; changed = true end
            if not item then
                item = self.callbacks.track(win, false, process.app)
                if item then item.inactive, changed = "unknown", true else incomplete = true end
            end
            if item then
                item.window, item.element = win, native
                update(item, native)
            end
        elseif native:attributeValue("AXSubrole") == "AXStandardWindow" then
            incomplete = true
        end
    end
    for id, item in pairs(self.items) do
        if item.pid == pid and not seen[id] then
            -- AXWindows can omit windows on another native Space. Never
            -- interpret a failed enumeration or a lone omission as a close.
            local native = item.element or ax.windowElement(item.window)
            if native and native:isValid() then
                update(item, native)
            elseif item.destroyed or item.missing then
                self:drop(item)
                changed = true
            else
                item.missing, incomplete = true, true
            end
        end
    end
    if incomplete then
        self:retry(process)
    else
        process.attempts = 0
        if process.retry then process.retry:stop(); process.retry = nil end
    end
    return changed
end

function Registry:sync(full)
    local dirty, changed = self.dirty, false
    self.dirty = {}
    if full or self.full then
        self.full = nil
        changed = true
        local running = {}
        for _, app in ipairs(hs.application.runningApplications()) do
            local pid = app:pid()
            running[pid] = true
            if app:kind() >= 0 then dirty[pid] = app end
        end
        for pid, process in pairs(self.processes) do
            if not running[pid] and not process.app:isRunning() then self.terminated[pid] = true end
        end
    end
    for pid in pairs(self.terminated) do
        local process = self.processes[pid]
        if process then stopProcess(process); self.processes[pid] = nil end
        for _, item in pairs(self.items) do
            if item.pid == pid then self:drop(item); changed = true end
        end
    end
    self.terminated = {}
    local active = {}
    if next(dirty) then
        for _, space in pairs(hs.spaces.activeSpaces() or {}) do active[space] = true end
    end
    for pid, source in pairs(dirty) do
        local process = self.processes[pid]
        if not process then
            local app = source ~= true and source or hs.application.applicationForPID(pid)
            -- Like hs.window.allWindows, skip helper processes that hang on AX queries.
            local bundle = app and app:bundleID()
            if app and app:kind() >= 0 and bundle ~= "org.pqrs.Karabiner-AXNotifier"
                and bundle ~= "com.apple.WebKit.WebContent" then
                process = { app = app, pid = pid, element = ax.applicationElement(app):setTimeout(0.25), attempts = 0 }
                self.processes[pid] = process
            end
        end
        if process then
            local ok, result = pcall(self.scan, self, process, active)
            if not ok then log.wf("Cannot scan %d: %s", pid, tostring(result)); self:retry(process)
            elseif result then changed = true end
        end
    end
    for id in pairs(self.titles) do
        local item = self.items[id]
        if item and not item.missing then self.callbacks.title(item.window) end
    end
    for id in pairs(self.moved) do
        local item = self.items[id]
        if item and not item.inactive and not item.missing then self.callbacks.moved(item) end
    end
    self.titles, self.moved = {}, {}
    return changed
end

function Registry:start()
    self.appWatcher = apps.new(function(_, event, app)
        local pid = app and app:pid()
        if event == apps.terminated then
            if not pid then self:request(); return end
            self.terminated[pid] = true
            self.dirty[pid] = nil
            self.callbacks.refresh()
        elseif event == apps.launched or event == apps.activated or event == apps.hidden or event == apps.unhidden then
            self:request(pid)
        end
    end):start()
    self.spaceWatcher = hs.spaces.watcher.new(function() self:request() end):start()
    local wake = hs.caffeinate.watcher
    self.wakeWatcher = wake.new(function(event)
        if event == wake.systemDidWake or event == wake.screensDidWake then self:request() end
    end):start()
end

function Registry:stop()
    for _, process in pairs(self.processes) do stopProcess(process) end
    self.processes = {}
    if self.appWatcher then self.appWatcher:stop() end
    if self.spaceWatcher then self.spaceWatcher:stop() end
    if self.wakeWatcher then self.wakeWatcher:stop() end
end

return Registry
