-- A reload releases native frames before the next filter enumerates windows.
-- Neither the resulting screen nor the enumeration order describes the strip.
local Bsp = require("wm.bsp")
local Layout = {}

-- Store plain coordinates in hs.settings, not hs.geometry objects.
local function rect(frame)
    if frame then return { x = frame.x, y = frame.y, w = frame.w, h = frame.h } end
end

function Layout.capture(desktop)
    local snapshot = { displays = {}, windows = {}, workspaces = {} }
    for _, display in ipairs(desktop.displays) do
        snapshot.displays[display.id] = { workspace = display.space.name,
            previous = display.previous and display.previous.name, active = display == desktop.active }
    end
    for name, space in pairs(desktop.spaces) do
        if space.bsp then
            snapshot.workspaces[name] = { mode = space.mode, tree = space.bsp:capture() }
        end
        for rank, item in ipairs(space.recent) do
            snapshot.windows[tostring(item.id)] = {
                pid = item.pid, bundle = item.bundle, workspace = name, rank = rank,
                floating = item.floating, summoned = item.summoned,
                floatFrame = rect(item.floatFrame), floatArea = rect(item.floatArea),
                ruleWorkspace = item.rule.workspace, ruleFloating = item.rule.floating,
            }
        end
        for index, column in ipairs(space.columns) do
            for row, item in ipairs(column) do
                local record = snapshot.windows[tostring(item.id)]
                record.column, record.row, record.width = index, row, column.width
            end
        end
    end
    return snapshot
end

-- Seed Desktop:update's normal hotplug path. Missing displays release their
-- workspaces, and a newly attached display gets the first unclaimed name.
function Layout.restoreDisplays(snapshot, desktop)
    for name, record in pairs(snapshot.workspaces or {}) do
        local space = desktop.spaces[name]
        if space then space.mode, space.bsp = record.mode, Bsp.restore(record.tree) end
    end
    for id, record in pairs(snapshot.displays or {}) do
        local space = desktop.spaces[record.workspace]
        if space and not desktop:displayFor(space) then
            local display = { id = id, space = space, previous = desktop.spaces[record.previous] }
            table.insert(desktop.displays, display)
            if record.active then desktop.active = display end
        end
    end
end

-- AX windows can arrive in any order, including after the initial scan. Insert
-- relative to surviving neighbors instead of leaving holes for closed windows.
function Layout.restoreWindow(snapshot, desktop, item)
    local records = snapshot.windows
    local record = records and records[tostring(item.id)]
    if not record or record.pid ~= item.pid or record.bundle ~= item.bundle
        or record.summoned ~= item.summoned or record.ruleWorkspace ~= item.rule.workspace
        or record.ruleFloating ~= item.rule.floating then return false end
    local space = desktop.spaces[record.workspace]
    if not space then return false end
    local function position(list, key)
        for i, member in ipairs(list) do
            local other = key == "column" and member[1] or member
            local prior = records[tostring(other.id)]
            if prior and prior.workspace == record.workspace and prior[key] and prior[key] >= record[key] then
                return i, prior[key] == record[key]
            end
        end
        return #list + 1, false
    end
    item.workspace, item.floating = space, record.floating
    if space.bsp and not item.floating then space.bsp:add(item, space:latest(false), true) end
    item.floatFrame, item.floatArea = record.floatFrame, record.floatArea
    local rank = position(space.recent, "rank")
    table.insert(space.recent, rank, item)
    if not item.floating then
        local index, exists = position(space.columns, "column")
        if not exists then table.insert(space.columns, index, { width = record.width }) end
        local column = space.columns[index]
        local row = position(column, "row")
        table.insert(column, row, item)
        item.column = column
    end
    return true
end

return Layout
