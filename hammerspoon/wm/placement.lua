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

-- macOS cannot clip a window at a shared edge. Slide it back onto its
-- display, behind the nearer columns. Raise only if the order is wrong.
local function stackPreviews(space, visible)
    local anchor = space:latest(false)
    local center
    for i, column in ipairs(space.columns) do
        if column == anchor.column then center = i; break end
    end
    local rank, layers = {}, {}
    for i, column in ipairs(space.columns) do
        local depth = math.abs(i - center)
        for _, item in ipairs(column) do
            if visible[item] then
                rank[item.id] = depth
                layers[depth] = layers[depth] or {}
                table.insert(layers[depth], item)
            end
        end
    end
    local front = space.recent[1]
    if front.floating then
        layers[-1] = {}
        for _, item in ipairs(space.recent) do
            if item.floating then
                rank[item.id] = -1
                table.insert(layers[-1], item)
            end
        end
    end
    -- Start at the deepest misplaced window, not the deepest visible one.
    -- Raising a correctly stacked Rex tile can steal focus from its float.
    local deepest, buried, repair = -1, {}, nil
    for _, id in ipairs(hs.window._orderedwinids()) do
        local depth = rank[id]
        if depth then
            if depth < deepest then
                buried[id] = true
                repair = math.max(repair or -1, depth)
            end
            deepest = math.max(deepest, depth)
        end
    end
    if not repair then return end
    -- Peers at the repair depth can stay put. Nearer layers must go back on top.
    for level = repair, -1, -1 do
        local layer = layers[level] or {}
        for i = #layer, 1, -1 do
            local item = layer[i]
            if item ~= front and (level < repair or buried[item.id]) then item.window:raise() end
        end
    end
    -- macOS can raise a different app's window behind the active window.
    for _, id in ipairs(hs.window._orderedwinids()) do
        if id == front.id then return end
        if rank[id] then front.window:raise(); return end
    end
end

local function floatFrame(item, area)
    if item.zoom then return area end
    local x, y, w, h
    if item.summoned then
        local size = item.popupSize
        w = size and math.min(area.w, size.w) or math.floor(area.w * 0.8)
        h = size and math.min(area.h, size.h) or math.floor(area.h * 0.85)
        x, y = area.x + math.floor((area.w - w) / 2), area.y + math.floor((area.h - h) / 2)
    else
        -- Scale from the last user-set frame, not an already rounded transfer.
        item.floatArea = item.floatArea or area
        local f, source = item.floatFrame or item.original, item.floatArea
        local sx, sy = area.w / source.w, area.h / source.h
        w = math.min(area.w, math.floor(f.w * sx + 0.5))
        h = math.min(area.h, math.floor(f.h * sy + 0.5))
        x = area.x + math.floor((f.x - source.x) * sx + 0.5)
        y = area.y + math.floor((f.y - source.y) * sy + 0.5)
    end
    return { x = math.max(area.x, math.min(x, area.x + area.w - w)),
        y = math.max(area.y, math.min(y, area.y + area.h - h)), w = w, h = h }
end

local function cancelCheck(item)
    if item.check then item.check:stop(); item.check = nil end
end

function Placement.windowMoved(item)
    if not item.floating or item.summoned or item.zoom or item.check or not item.placedArea then return end
    local frame = item.window:frame()
    if frame and not equal(item.placed, frame) then
        item.floatFrame, item.floatArea = frame, item.placedArea
        item.placed = frame
    end
end

local function place(item, frame, area)
    local previous, previousArea = item.placed, item.placedArea
    item.placedArea = area
    if equal(previous, frame) then return end
    cancelCheck(item)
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
    if area and not item.summoned and (previousArea ~= area or not previous
        or previous.w ~= frame.w or previous.h ~= frame.h) then
        -- macOS can constrain a resize to the old screen. Retry once after the move.
        item.check = hs.timer.doAfter(0.1, function()
            item.check = nil
            if item.placed ~= frame or item.window:id() ~= item.id then return end
            local actual = item.window:frame()
            if actual and not equal(actual, frame) then
                item.window:setFrameWithWorkarounds(frame, 0)
            end
        end)
    end
    return true
end

-- Rex can restore its initial frame after the first AX write, even after
-- session.select returns. Check this placement only, never a later move.
function Placement.verifySummon(item)
    cancelCheck(item)
    local target = item.placed
    if not target or not target.w or item.zoom then return end
    local delays = { 0.06, 0.16, 0.35 }
    local function check(attempt)
        item.check = nil
        if item.placed ~= target or not item.summoned or item.window:id() ~= item.id then return end
        local actual = item.window:frame()
        if not actual then return end
        local centered = math.abs(actual.x + actual.w / 2 - target.x - target.w / 2) <= 1
            and math.abs(actual.y + actual.h / 2 - target.y - target.h / 2) <= 1
        -- The edit popup can be taller than requested due to Rex's minimum size.
        if not centered or (not item.popupSize and (actual.w ~= target.w or actual.h ~= target.h)) then
            item.placed = nil
            place(item, target, item.placedArea)
        end
        if delays[attempt] then
            item.check = hs.timer.doAfter(delays[attempt], function() check(attempt + 1) end)
        end
    end
    check(1)
end

function Placement.apply(desktop, windows)
    -- Keep one pixel at an outside corner so macOS will accept the move.
    local corner
    local visible, folded = {}, {}
    for _, display in ipairs(desktop.displays) do
        local f = display.full
        if not corner or f.x + f.w - 1 > corner.x then
            corner = { x = f.x + f.w - 1, y = f.y + f.h - 1 }
        end
        for item, frame in pairs(display.space:frames(display.area)) do
            if overlapsOther(frame, display, desktop.displays) then
                local area = display.area
                frame.x = math.max(area.x, math.min(frame.x, area.x + area.w - frame.w))
                folded[display.space] = true
            end
            visible[item] = frame
        end
        for _, item in ipairs(display.space.recent) do
            if item.floating then visible[item] = floatFrame(item, display.area) end
        end
    end
    for _, item in pairs(windows) do
        if not visible[item] then place(item, corner) end
    end
    for item, frame in pairs(visible) do
        local display = desktop:displayFor(item.workspace)
        if place(item, frame, display.area) and item.summoned then Placement.verifySummon(item) end
    end
    for space in pairs(folded) do stackPreviews(space, visible) end
end

function Placement.release(item)
    cancelCheck(item)
    if item.placed and item.window:id() and not item.window:isFullScreen() then
        item.window:setFrameInScreenBounds(item.original, 0)
    end
end

return Placement
