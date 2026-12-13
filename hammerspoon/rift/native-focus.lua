-- Watch only the frontmost application and its focused window. In particular,
-- don't start hs.window.filter's all-app watcher during a config reload.
local ax = require("hs.axuielement")
local apps = require("hs.application.watcher")
local Focus = {}
Focus.__index = Focus
local log = hs.logger.new("rift-focus")

local function release(record)
    if record and record.observer then
        record.observer:stop():callback(nil)
        record.observer = nil
    end
end

function Focus:schedule()
    if self.pending then return end
    self.pending = hs.timer.doAfter(0, function()
        self.pending = nil
        self:refresh()
    end)
end

function Focus:watch(record, app, native)
    local observer = ax.observer.new(record.pid)
    record.observer = observer
    observer:callback(function(_, _, event)
        if event == "AXUIElementDestroyed" then
            if self.current == record then self.current = nil
            elseif self.closing == record then self.closing = nil
            else return end
            release(record)
            self:schedule()
            self.closed(record)
        elseif self.current == record then
            if event == "AXMoved" or event == "AXResized" then
                self.geometry()
            else
                self:schedule()
            end
        end
    end)
    -- Applications can reject individual notifications. Keep the others and
    -- let Rift's Mach events cover focus changes for unsupported clients.
    local function listen(element, name)
        local ok, err = pcall(observer.addWatcher, observer, element, name)
        if not ok then log.d(tostring(err)) end
    end
    listen(ax.applicationElement(app), "AXFocusedWindowChanged")
    if native then
        local element = ax.windowElement(native)
        for _, name in ipairs({ "AXUIElementDestroyed", "AXMoved", "AXResized",
            "AXWindowMiniaturized", "AXWindowDeminiaturized" }) do
            listen(element, name)
        end
    end
    observer:start()
end

function Focus:refresh()
    local native = hs.window.focusedWindow()
    local app = native and native:application() or hs.application.frontmostApplication()
    local pid, id = app and app:pid(), native and native:id()
    if not id or id <= 0 then native, id = nil, nil end
    local previous = self.current
    if previous and previous.pid == pid and previous.id == id and previous.observer then
        self.changed(previous)
        return
    end
    -- macOS can announce the successor before the close notification. Retain
    -- that predecessor only if its AX window is already gone. Moving away from
    -- a live window never authorizes a later close to take focus back.
    if previous and previous.native then
        release(self.closing)
        self.closing = nil
        local role = previous.native:role()
        if not role or role == "" then self.closing = previous else release(previous) end
    else
        release(previous)
    end
    self.current = nil
    if pid then
        local record = { native = native, pid = pid, id = id }
        self.current = record
        local ok, err = pcall(self.watch, self, record, app, native)
        if not ok then release(record); log.w(tostring(err)) end
    end
    self.changed(self.current)
end

function Focus.new(changed, closed, geometry)
    local self = setmetatable({ changed = changed, closed = closed, geometry = geometry }, Focus)
    self.apps = apps.new(function(_, event)
        if event == apps.activated or event == apps.deactivated or event == apps.hidden
            or event == apps.unhidden or event == apps.terminated then self:schedule() end
    end):start()
    return self
end

function Focus:stop()
    self.apps:stop()
    if self.pending then self.pending:stop(); self.pending = nil end
    release(self.current)
    release(self.closing)
    self.current, self.closing = nil, nil
end

return Focus
