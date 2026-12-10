-- One click-through outline for the native focused window; no border daemon.
-- Webex shows its multitasking mini window when it considers the meeting
-- window covered. A window-sized overlay counts as covering, and so do strips
-- that overlap the window's entire outer edge. Draw four edge strips inset from
-- the frame so neither the interior nor the outermost edge is overlapped.
require("hs.canvas")
require("hs.window")
require("hs.window.filter")
require("hs.uielement.watcher")
require("hs.timer")
require("hs.eventtap")
local Border = {}
Border.__index = Border
local width, radius = 2, 12 -- Points; radius is an approximation of native macOS corners.
local inset = 1 -- Points left uncovered at the window edge (see header).
local settleTime = 0.35

local function now() return hs.timer.absoluteTime() / 1e9 end

local function presentedFrame(id)
    for _, entry in ipairs(hs.window.list()) do
        if entry.kCGWindowNumber == id and entry.kCGWindowIsOnscreen then
            local bounds = entry.kCGWindowBounds
            return { x = bounds.X, y = bounds.Y, w = bounds.Width, h = bounds.Height }
        end
    end
end

local function sameFrame(a, b, tolerance)
    return a and b and math.abs(a.x - b.x) <= tolerance and math.abs(a.y - b.y) <= tolerance
        and math.abs(a.w - b.w) <= tolerance and math.abs(a.h - b.h) <= tolerance
end

local sides = { "top", "bottom", "left", "right" }

local function newStrip()
    local canvas = assert(hs.canvas.new({ x = 0, y = 0, w = 1, h = 1 }))
    -- One level below floating: above normal app windows (including windows
    -- Rift floats), but below floating panels such as Webex's mini window.
    -- Sharing their level would put the outline on top whenever it moves.
    canvas:level(hs.canvas.windowLevels.floating - 1):behaviorAsLabels({ "canJoinAllSpaces", "transient", "ignoresCycle" })
    canvas:clickActivating(false):canvasMouseEvents(false, false, false, false)
    return canvas
end

function Border.new()
    local strips = {}
    for _, side in ipairs(sides) do strips[side] = newStrip() end
    return setmetatable({ strips = strips }, Border)
end

function Border:hide()
    if not self.frame then return end
    self.frame = nil
    for _, canvas in pairs(self.strips) do canvas:hide() end
end

function Border:clear()
    if self.watcher then self.watcher:stop(); self.watcher = nil end
    self.windowId = nil
    self:hide()
end

function Border:scheduleRefresh()
    self.settleUntil = now() + settleTime
    if self.pending then return end
    self.pending = hs.timer.doAfter(0, function()
        self.pending = nil
        self:refresh()
    end)
end

function Border:expectFocus(id)
    if id ~= self.expectedId and (id ~= self.windowId or self.expectedId) then
        self.expectedId, self.focusUntil = id, now() + settleTime
        self:hide()
    end
    self:scheduleRefresh()
end

function Border:waitForFrame()
    self:hide()
    if self.pending or now() >= self.settleUntil then return end
    self.pending = hs.timer.doAfter(0.02, function()
        self.pending = nil
        self:refresh()
    end)
end

function Border:refresh()
    if self.dragging then
        if hs.eventtap.checkMouseButtons().left then return end
        self.dragging = nil
    end
    local window = hs.window.focusedWindow()
    local id = window and window:id()
    if self.expectedId then
        if id ~= self.expectedId and now() < self.focusUntil then self:waitForFrame(); return end
        self.expectedId = nil
    end
    -- Native focus remains authoritative. Rift can select a column before
    -- macOS focuses it, but never draw on that selection until focus agrees.
    if not id or not window:isStandard() or not window:isVisible() or window:isFullScreen() then
        self:clear()
        return
    end
    if self.windowId ~= id then
        self:clear()
        self.windowId = id
        local events = hs.uielement.watcher
        self.watcher = assert(window:newWatcher(function(_, event)
            if event == events.elementDestroyed then self:clear() end
            if (event == events.windowMoved or event == events.windowResized)
                and hs.eventtap.checkMouseButtons().left then
                -- A separate canvas cannot track a native drag smoothly.
                self.dragging = true
                self:hide()
                return
            end
            self:scheduleRefresh()
        end))
        -- Observe geometry directly; window.filter coalesces it for 0.5 s.
        self.watcher:start({ events.windowMoved, events.windowResized, events.elementDestroyed })
    end
    -- AX can report the requested position before WindowServer presents it.
    -- Wait through that disagreement instead of drawing an outline ahead of it.
    local native = window:frame()
    local shown = presentedFrame(id)
    if not shown or (now() < self.settleUntil and not sameFrame(shown, native, 1)) then
        self:waitForFrame()
        return
    end
    local frame = {
        x = shown.x + inset, y = shown.y + inset,
        w = shown.w - inset * 2, h = shown.h - inset * 2,
    }
    if frame.w <= width * 2 or frame.h <= width * 2 then self:hide(); return end
    if sameFrame(self.frame, frame, 0) then return end
    self.frame = frame
    -- Top and bottom strips are tall enough to contain the rounded corners;
    -- side strips cover only the straight edges between them.
    local corner = math.min(radius, math.floor(frame.h / 2))
    local rects = {
        top = { x = frame.x, y = frame.y, w = frame.w, h = corner },
        bottom = { x = frame.x, y = frame.y + frame.h - corner, w = frame.w, h = corner },
        left = { x = frame.x, y = frame.y + corner, w = width, h = frame.h - corner * 2 },
        right = { x = frame.x + frame.w - width, y = frame.y + corner, w = width, h = frame.h - corner * 2 },
    }
    for side, rect in pairs(rects) do
        local canvas = self.strips[side]
        if rect.w <= 0 or rect.h <= 0 then
            canvas:hide()
        else
            canvas:frame(rect)
            -- Each strip draws the full outline in inset-frame coordinates
            -- and clips to its own bounds, so the strips join seamlessly.
            canvas:replaceElements({
                type = "rectangle", action = "stroke", strokeWidth = width,
                strokeColor = { red = 139 / 255, green = 213 / 255, blue = 176 / 255, alpha = 1 },
                -- Draw entirely inside the window frame, including at screen edges.
                frame = {
                    x = frame.x - rect.x + width / 2, y = frame.y - rect.y + width / 2,
                    w = frame.w - width, h = frame.h - width,
                },
                roundedRectRadii = { xRadius = radius - width / 2, yRadius = radius - width / 2 },
                trackMouseDown = false, trackMouseUp = false,
                trackMouseEnterExit = false, trackMouseMove = false,
            })
            canvas:show()
        end
    end
end

function Border:start()
    if self.filter then return end
    self.mouseUp = hs.eventtap.new({ hs.eventtap.event.types.leftMouseUp }, function()
        if self.dragging then
            self.dragging = nil
            self:scheduleRefresh()
        end
        return false -- Observe release without consuming it.
    end):start()
    local events = hs.window.filter
    self.filter = events.new(true)
    self.filter:subscribe({
        events.windowFocused, events.windowUnfocused,
        events.windowOnScreen, events.windowNotOnScreen,
        events.windowFullscreened, events.windowUnfullscreened,
        events.windowNotVisible, events.windowDestroyed,
    }, function(window, _, event)
        if window:id() == self.windowId and (event == events.windowUnfocused
            or event == events.windowNotOnScreen or event == events.windowNotVisible
            or event == events.windowDestroyed) then self:clear() end
        self:scheduleRefresh()
    end)
    self:scheduleRefresh()
end

function Border:delete()
    if self.mouseUp then self.mouseUp:stop(); self.mouseUp = nil end
    if self.filter then self.filter:delete(); self.filter = nil end
    if self.pending then self.pending:stop(); self.pending = nil end
    self:clear()
    for _, canvas in pairs(self.strips) do canvas:delete() end
end

function Border:status()
    return { window = self.windowId }
end

return Border
