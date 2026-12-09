local ax = require("hs.axuielement")
local application = require("hs.application")
local eventtap = require("hs.eventtap")
local keycodes = require("hs.keycodes")
local logger = require("hs.logger")
local timer = require("hs.timer")
local uiWatcher = require("hs.uielement.watcher")
local AX = require("nav.ax")

local Session = {}
Session.__index = Session
local log = logger.new("nav")
local types = eventtap.event.types
local active
local sliceNs = 8e6

function Session:close()
    if active ~= self then return end
    active = nil
    for _, resource in ipairs({ "tap", "focusTimer", "appWatcher", "windowWatcher", "scanTimer", "keyTimer", "closeTimer" }) do
        if self[resource] then self[resource]:stop(); self[resource] = nil end
    end
    self.scan, self.pending = nil, nil
    if self.onClose then self.onClose(self) end
    if self.overlay then self.overlay:delete(); self.overlay = nil end
end

function Session:isActive()
    return active == self
end

function Session:guard(fn, ...)
    if not self:isActive() or self.closeTimer then return end
    local ok, result = xpcall(fn, debug.traceback, ...)
    if ok then return result end
    self:close()
    log.e(result)
end

function Session:checkFocus()
    if eventtap.isSecureInputEnabled() then self:close(); return false end
    local app, window = AX.focus()
    if not app or app:pid() ~= self.pid or (window and window:id()) ~= self.windowId then
        self:close()
        return false
    end
    return true
end

-- A suppressing tap must return before AX, canvas updates or injected clicks.
function Session:defer(fn, ...)
    self.pending[#self.pending + 1] = table.pack(fn, ...)
    if self.keyTimer then return end
    self.keyTimer = timer.doAfter(0, function()
        local pending = self.pending
        self.keyTimer, self.pending = nil, {}
        self:guard(function()
            if not self:checkFocus() then return end
            for _, action in ipairs(pending) do
                if not self:isActive() then break end
                action[1](self, table.unpack(action, 2, action.n))
            end
        end)
    end)
end

function Session:cancel()
    if not self.closeTimer then
        self.closeTimer = timer.doAfter(0, function() self:close() end)
    end
end

function Session.open(keyDown, keyUp, setup)
    if active then active:close() end
    local self = setmetatable({ swallowed = {}, pending = {} }, Session)
    active = self
    self:guard(function()
        local app, window = AX.focus()
        if not app or eventtap.isSecureInputEnabled() then self:close(); return end
        self.pid, self.windowId = app:pid(), window and window:id()
        local context = { app = app, window = window, displays = AX.displays(), appAX = ax.applicationElement(app) }
        if not context.appAX then self:close(); return end
        self.tap = eventtap.new({ types.keyDown, types.keyUp,
            types.leftMouseDown, types.rightMouseDown, types.otherMouseDown }, function(event)
            return self:guard(function()
                local kind = event:getType()
                if kind ~= types.keyDown and kind ~= types.keyUp then self:cancel(); return false end
                local code = event:getKeyCode()
                local key = keycodes.map[code]
                if kind == types.keyUp then
                    if not self.swallowed[code] then return false end
                    self.swallowed[code] = nil
                    if keyUp then keyUp(self, key) end
                    return true
                end
                if key == "escape" then self:cancel(); return true end
                local handled = keyDown(self, key, event, event:getFlags())
                if handled then self.swallowed[code] = true end
                return handled == true
            end) == true
        end):start()
        self.appWatcher = application.watcher.new(function(_, event, changed)
            if event == application.watcher.activated and changed and changed:pid() ~= self.pid then self:close() end
        end):start()
        self.windowWatcher = app:newWatcher(function()
            self:guard(self.checkFocus, self)
        end)
        if self.windowWatcher then self.windowWatcher:start({ uiWatcher.focusedWindowChanged }) end
        -- Not all apps notify on every focus change (including Rift's Space moves).
        self.focusTimer = timer.doEvery(0.05, function()
            self:guard(function()
                if not self.tap:isEnabled() then self:close(); return end
                self:checkFocus()
            end)
        end)
        setup(self, context)
    end)
    return self
end

function Session:run(work, finished)
    local deadline
    self.scan = coroutine.create(function()
        return work(function()
            if timer.absoluteTime() >= deadline then coroutine.yield() end
        end)
    end)
    local function step()
        self.scanTimer = nil
        self:guard(function()
            if not self:checkFocus() then return end
            deadline = timer.absoluteTime() + sliceNs
            local ok, result = coroutine.resume(self.scan)
            if not ok then error(debug.traceback(self.scan, result), 0) end
            if coroutine.status(self.scan) == "dead" then
                self.scan = nil
                if self:checkFocus() then finished(result) end
            else
                self.scanTimer = timer.doAfter(0.001, step)
            end
        end)
    end
    self.scanTimer = timer.doAfter(0, step)
end

return Session
