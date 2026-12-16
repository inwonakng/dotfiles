-- Keep AX writes out of the workspace model. A parked window is still a
-- normal macOS window: no minimization, Space switches or app-wide hiding.
local popup = require("wm.config").layout.popup
local Placement = {}
local log = hs.logger.new("wm.place", "info")

function Placement.debug(enabled)
    log.setLogLevel(enabled and "debug" or "info")
end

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

-- Start at the deepest misplaced window, not the deepest visible one.
-- Raising a correctly stacked Rex tile can steal focus from its float.
local function inversions(rank)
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
    return repair, buried
end

local function centerColumn(space, anchor)
    for i, column in ipairs(space.columns) do
        if column == anchor.column then return i end
    end
end

-- On shared edges macOS cannot clip previews, so nearer columns cover
-- farther ones. Only the focused float needs to stay above the tiles.
local function stack(display, visible, folded, raised)
    local space = display.space
    local front = space:latest()
    if not front or not (folded or front.floating) then display.refused = nil; return end
    local anchor = space:latest(false)
    if not anchor then display.refused = nil; return end
    local center = centerColumn(space, anchor)
    local rank, layers = {}, {}
    for i, column in ipairs(space.columns) do
        local depth = folded and math.abs(i - center) or 0
        for _, item in ipairs(column) do
            if visible[item] then
                rank[item.id] = depth
                layers[depth] = layers[depth] or {}
                table.insert(layers[depth], item)
            end
        end
    end
    if front.floating then rank[front.id] = -1 end
    local repair, buried = inversions(rank)
    if not repair then display.refused = nil; return end
    local function raise(item)
        log.df("Raise %d for stack on %s", item.id, space.name)
        raised[item] = true
        item.window:raise()
    end
    -- Peers at the repair depth can stay put. Nearer layers must go back on top.
    local plan = {}
    for level = repair, 0, -1 do
        local layer = layers[level] or {}
        for i = #layer, 1, -1 do
            local item = layer[i]
            if item ~= front and (level < repair or buried[item.id]) then table.insert(plan, item) end
        end
    end
    local refused = display.refused
    if refused and refused.front == front and #refused == #plan then
        local same = true
        for i, item in ipairs(plan) do if refused[i] ~= item then same = false; break end end
        if same then return end
    end
    for _, item in ipairs(plan) do raise(item) end
    -- macOS can raise a different app's window behind the active window.
    for _, id in ipairs(hs.window._orderedwinids()) do
        if id == front.id then break end
        if rank[id] then raise(front); break end
    end
    display.refused = nil
    local remaining, misplaced = inversions(rank)
    if remaining then
        log.wf("Stack on %s still out of order at %d", space.name, next(misplaced))
        plan.front = front
        display.refused = plan
    end
end

local function floatFrame(item, area)
    if item.zoom then return area end
    local x, y, w, h
    if item.summoned then
        local size = item.popupSize
        w = size and math.min(area.w, size.w) or math.floor(area.w * popup.width)
        h = size and math.min(area.h, size.h) or math.floor(area.h * popup.height)
        x, y = area.x + math.floor((area.w - w) / 2), area.y + math.floor((area.h - h) / 2)
    else
        -- Scale from the last user-set frame, not an already rounded transfer.
        if not item.floatFrame then item.floatFrame, item.floatArea = item.original, area end
        local f, source = item.floatFrame, item.floatArea
        local sx, sy = area.w / source.w, area.h / source.h
        w = math.min(area.w, math.floor(f.w * sx + 0.5))
        h = math.min(area.h, math.floor(f.h * sy + 0.5))
        x = area.x + math.floor((f.x - source.x) * sx + 0.5)
        y = area.y + math.floor((f.y - source.y) * sy + 0.5)
    end
    return { x = math.max(area.x, math.min(x, area.x + area.w - w)),
        y = math.max(area.y, math.min(y, area.y + area.h - h)), w = w, h = h }
end

local function cancelRequest(item)
    local request = item.placement
    if request and request.check then request.check:stop() end
    item.placement = nil
end

function Placement.invalidate(item)
    cancelRequest(item)
    item.scrollFit = nil
end

local function matches(item, target, actual)
    if not actual then return false end
    -- macOS may clamp the title bar vertically when parking offscreen.
    if not target.w then return actual.x == target.x end
    if item.popupSize and not item.zoom then
        -- Rex can enforce a larger minimum size for the editor popup.
        return actual.w >= target.w and actual.h >= target.h
            and math.abs(actual.x + actual.w / 2 - target.x - target.w / 2) <= 1
            and math.abs(actual.y + actual.h / 2 - target.y - target.h / 2) <= 1
    end
    return equal(target, actual)
end

local function writeFrame(item, target, recovery, moveOnly)
    log.df("%s %d at %.1f,%.1f", recovery and "Correct" or target.w and "Place" or "Park",
        item.id, target.x, target.y)
    if not target.w or moveOnly then
        item.window:setTopLeft({ x = target.x, y = target.y })
    elseif recovery and not item.summoned then
        -- setFrameWithWorkarounds can keep both dimensions of its inset
        -- frame when the app clamps just one. Retry the requested size in place.
        item.window:setTopLeft({ x = target.x, y = target.y })
        item.window:setSize({ w = target.w, h = target.h })
    else
        item.window:setFrame(target, 0)
        if item.popupSize and not item.zoom then
            local actual = item.window:size()
            if actual.h ~= target.h or actual.w ~= target.w then
                item.window:setTopLeft({ x = target.x + (target.w - actual.w) / 2,
                    y = target.y + (target.h - actual.h) / 2 })
            end
        end
    end
end

-- Only trust a smaller size after the in-place resize has settled. Keep the
-- layout target intact so the next render doesn't retry the same resize.
local function fitTile(request, actual)
    local target, area = request.target, request.area
    if not area then return end
    local dx, dy = target.w - actual.w, target.h - actual.h
    if dx < 0 or dy < 0 or (dx == 0 and dy == 0) then return end
    -- Keep a scrolling preview against the visible edge of its column.
    local x = target.x + math.floor(dx / 2)
    if target.x < area.x then x = target.x + dx
    elseif target.x + target.w > area.x + area.w then x = target.x end
    local y = target.y + math.floor(dy / 2)
    return { x = x, y = y, w = actual.w, h = actual.h }
end

-- One outstanding operation per window. Notifications never replenish the
-- recovery budget. Rex can restore a stale frame after session.select returns.
local function verify(item, request)
    local function check(final)
        if item.placement ~= request or item.window:id() ~= item.id then return end
        request.check = nil
        local actual = item.window:frame()
        if not matches(item, request.fitted or request.target, actual) then
            if actual and not request.corrected then
                request.corrected = true
                writeFrame(item, request.target, true)
            else
                local fitted = actual and not item.floating and not request.fitted and fitTile(request, actual)
                if not fitted then
                    request.failed = true
                    log.wf("Frame for %d did not settle (observed %s)", item.id, tostring(actual))
                    return
                end
                request.fitted = fitted
                if fitted.w < request.target.w and not item.zoom and not item.scrollFit
                    and item.workspace.mode == "scrolling" then
                    item.scrollFit = { target = request.target, size = fitted }
                    request.reflow()
                    if item.placement ~= request then return end
                end
                if equal(fitted, actual) then return end
                writeFrame(item, fitted, true, true)
            end
        elseif final or not item.summoned or not request.area then
            return
        end
        -- Check the result once, even when the late Rex restore was the
        -- first mismatch. A matching observation never triggers a write.
        local lateRestore = not final and item.summoned and request.area
        request.check = hs.timer.doAfter(lateRestore and 0.45 or 0.1, function() check(true) end)
    end
    request.check = hs.timer.doAfter(0.1, function() check(false) end)
end

-- Read AX geometry before the first visible move. A workspace switch usually
-- only changes positions, so avoid sending size changes to those windows.
local function prepare(batch, item, frame, area, recheck)
    local previous = item.placement
    if not recheck and previous and equal(previous.target, frame) then
        previous.area = area
        return
    end
    local actual = item.window:frame()
    local write = not matches(item, frame, actual)
    table.insert(batch, { item = item, frame = frame, area = area, write = write,
        moveOnly = actual and actual.w == frame.w and actual.h == frame.h })
end

local function commit(batch, reflow)
    for _, change in ipairs(batch) do
        local item = change.item
        cancelRequest(item)
        item.placement = { target = change.frame, area = change.area, reflow = reflow }
        if change.write then writeFrame(item, change.frame, false, change.moveOnly) end
    end
    -- Start the settling period only after the whole batch has landed.
    for _, change in ipairs(batch) do
        if change.write or (change.item.summoned and change.area) then
            verify(change.item, change.item.placement)
        end
    end
end

function Placement.verify(item)
    local request = item.placement
    if not request or not request.area or item.zoom then return end
    local batch = {}
    prepare(batch, item, request.target, request.area, true)
    commit(batch, request.reflow)
end

function Placement.windowMoved(item)
    local request = item.placement
    if not request then return end
    local frame = item.window:frame()
    if not frame then return end
    if matches(item, request.fitted or request.target, frame) then
        request.failed = nil
        if request.check and not item.summoned then
            request.check:stop()
            request.check = nil
        end
    elseif request.check then
        return -- Intermediate AX notification. The outstanding check reads the final frame.
    elseif item.floating and not item.summoned and not item.zoom and request.area then
        item.floatFrame, item.floatArea = frame, request.area
        request.target, request.failed = frame, nil
        return true -- The saved layout changed without a render.
    elseif not request.failed then
        -- An external move is a new observation, not a new layout command.
        verify(item, request)
    end
end

-- Place the focus and its underlying tile before exposing peripheral windows.
local function prepareIncoming(batch, display, visible)
    local space = display.space
    local front, anchor = space:latest(), space:latest(false)
    local function add(item)
        if visible[item] then prepare(batch, item, visible[item], display.area) end
    end
    if not front then return end
    add(front)
    if anchor and anchor ~= front then add(anchor) end
    for _, item in ipairs(space.recent) do
        if item.floating and item ~= front then add(item) end
    end
    if not anchor then return end
    local center = centerColumn(space, anchor)
    local function addColumn(index)
        for _, item in ipairs(space.columns[index] or {}) do
            if item ~= anchor then add(item) end
        end
    end
    addColumn(center)
    for distance = 1, math.max(center - 1, #space.columns - center) do
        addColumn(center - distance)
        addColumn(center + distance)
    end
end

function Placement.apply(desktop, windows, reflow)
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
            if item.floating and not item.inactive then visible[item] = floatFrame(item, display.area) end
        end
    end
    -- AX has no atomic cross-app commit. Stage the destination underneath
    -- the outgoing windows, then remove those back to front to avoid flashes.
    local batch, outgoing = {}, {}
    if desktop.active then prepareIncoming(batch, desktop.active, visible) end
    for _, display in ipairs(desktop.displays) do
        if display ~= desktop.active then prepareIncoming(batch, display, visible) end
    end
    for _, item in pairs(windows) do
        if not item.inactive and not visible[item] then prepare(outgoing, item, corner) end
    end
    if #outgoing > 1 then
        local order = {}
        for i, id in ipairs(hs.window._orderedwinids()) do order[id] = i end
        table.sort(outgoing, function(a, b)
            return (order[a.item.id] or math.huge) > (order[b.item.id] or math.huge)
        end)
    end
    for _, change in ipairs(outgoing) do table.insert(batch, change) end
    commit(batch, reflow)
    local raised = {}
    for _, display in ipairs(desktop.displays) do stack(display, visible, folded[display.space], raised) end
    return raised
end

function Placement.release(item)
    local request = item.placement
    Placement.invalidate(item)
    if request and item.window:id() and not item.window:isFullScreen() then
        log.df("Release %d", item.id)
        item.window:setFrameInScreenBounds(item.original, 0)
    end
end

return Placement
