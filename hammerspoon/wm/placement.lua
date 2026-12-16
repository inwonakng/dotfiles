-- Keep AX writes out of the workspace model. A parked window is still a
-- normal macOS window: no minimization, Space switches or app-wide hiding.
local Placement = {}

local function equal(a, b)
    return a and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

local function overlapsOther(frame, display, displays)
    for _, other in ipairs(displays) do
        local area = other.full
        if other ~= display and frame.x < area.x + area.w and frame.x + frame.w > area.x
            and frame.y < area.y + area.h and frame.y + frame.h > area.y then return true end
    end
    return false
end

local function floatFrame(item, area)
    if item.zoom then return area end
    local f = item.floatFrame or item.original
    local w = math.min(area.w, f.w)
    local h = math.min(area.h, f.h)
    local x, y = f.x, f.y
    if item.summoned then
        local size = item.popupSize
        w = size and math.min(area.w, size.w) or math.floor(area.w * 0.8)
        h = size and math.min(area.h, size.h) or math.floor(area.h * 0.85)
        x, y = area.x + math.floor((area.w - w) / 2), area.y + math.floor((area.h - h) / 2)
    end
    return { x = math.max(area.x, math.min(x, area.x + area.w - w)),
        y = math.max(area.y, math.min(y, area.y + area.h - h)), w = w, h = h }
end

local function place(item, frame)
    if equal(item.placed, frame) then return end
    if frame.w then
        item.window:setFrame(frame, 0)
        if item.popupSize and not item.zoom then
            -- Rex may enforce a taller minimum height for the edit popup.
            local actual = item.window:size()
            if actual.h ~= frame.h or actual.w ~= frame.w then
                item.window:setTopLeft({ x = frame.x + (frame.w - actual.w) / 2,
                    y = frame.y + (frame.h - actual.h) / 2 })
            end
        end
    else
        item.window:setTopLeft(frame)
    end
    item.placed = frame
end

function Placement.apply(desktop, windows)
    -- Keep one pixel at an outside corner so macOS will accept the move.
    local corner
    local visible = {}
    for _, display in ipairs(desktop.displays) do
        local f = display.full
        if not corner or f.x + f.w - 1 > corner.x then
            corner = { x = f.x + f.w - 1, y = f.y + f.h - 1 }
        end
        for item, frame in pairs(display.space:frames(display.area)) do
            -- A column peeking in at a shared edge would cover the next screen.
            if not overlapsOther(frame, display, desktop.displays) then visible[item] = frame end
        end
        for _, item in ipairs(display.space.recent) do
            if item.floating then visible[item] = floatFrame(item, display.area) end
        end
    end
    for _, item in pairs(windows) do
        if not visible[item] then place(item, corner) end
    end
    for item, frame in pairs(visible) do place(item, frame) end
end

function Placement.release(item)
    if item.placed and item.window:id() and not item.window:isFullScreen() then
        item.window:setFrameInScreenBounds(item.original, 0)
    end
end

return Placement
