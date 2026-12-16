local Workspace = require("wm.workspace")
local config = require("wm.config")
local Desktop = {}
Desktop.__index = Desktop
Desktop.names = config.workspaces.names

function Desktop.new()
    local self = setmetatable({ spaces = {}, displays = {} }, Desktop)
    for name in Desktop.names:gmatch(".") do
        assert(not self.spaces[name], "Duplicate workspace " .. name)
        self.spaces[name] = Workspace.new(name)
    end
    for name, options in pairs(config.workspaces.overrides) do
        assert(self.spaces[name], "Unknown workspace " .. name)
        assert(not options.display or config.displays[options.display], "Unknown display for workspace " .. name)
    end
    return self
end

function Desktop:displayFor(space)
    for _, display in ipairs(self.displays) do
        if display.space == space then return display end
    end
end

-- Resolve pins against connected UUIDs only. Unplugged workspaces return
-- to the shared pool until their display reconnects.
function Desktop:update(screens, main)
    if #screens == 0 then return end
    local connected = {}
    local active, primary
    for _, display in ipairs(screens) do
        connected[display.id] = display
        if display.id == main then primary = display end
    end
    for alias, id in pairs(config.displays) do
        if connected[id] then connected[id].alias = alias end
    end
    local pins, first, shared = {}, {}, {}
    for name in Desktop.names:gmatch(".") do
        local options = config.workspaces.overrides[name]
        local owner = options and connected[config.displays[options.display]]
        if owner then
            pins[self.spaces[name]] = owner
            first[owner] = first[owner] or self.spaces[name]
        else
            table.insert(shared, self.spaces[name])
        end
    end
    table.sort(screens, function(a, b)
        if a.area.x == b.area.x then return a.area.y < b.area.y end
        return a.area.x < b.area.x
    end)
    -- A visible workspace may need to follow its monitor after a reload
    -- or reconnect. Prefer the active workspace if several share a pin.
    for _, old in ipairs(self.displays) do
        local display = connected[old.id]
        if display then display.previous = old.previous end
        local owner = pins[old.space] or display
        if owner and (not owner.space or old == self.active) then
            owner.space = old.space
            if old == self.active then active = owner end
        end
    end
    -- Reserve a shared workspace for each display without pins before
    -- keeping any shared workspaces on displays that have a pinned option.
    local spare, used = #shared, {}
    for _, display in ipairs(screens) do
        if not first[display] then spare = spare - 1 end
    end
    assert(spare >= 0, "Not enough unpinned workspaces for connected displays")
    for _, display in ipairs(screens) do
        if first[display] and not pins[display.space] then
            if display.space and spare > 0 then spare = spare - 1
            else display.space = first[display] end
        end
        if display.space then used[display.space] = true end
    end
    local nextSpace = 1
    for _, display in ipairs(screens) do
        if not display.space then
            while used[shared[nextSpace]] do nextSpace = nextSpace + 1 end
            display.space = shared[nextSpace]
            nextSpace = nextSpace + 1
        end
        if display.previous == display.space then display.previous = nil end
    end
    self.displays, self.pins = screens, pins
    self.active = active or primary or screens[1]
end

function Desktop:show(space)
    local display = self:displayFor(space)
    if not display then
        display = self.pins[space] or self.active
        display.previous, display.space = display.space, space
    end
    self.active = display
end

function Desktop:adjacent(direction)
    for i, display in ipairs(self.displays) do
        if display == self.active then
            return self.displays[(i - 1 + direction) % #self.displays + 1]
        end
    end
end

function Desktop:swapAdjacent(direction)
    local source, target = self.active, self:adjacent(direction)
    if source == target or self.pins[source.space] or self.pins[target.space] then return false end
    source.previous, target.previous = source.space, target.space
    source.space, target.space = target.space, source.space
    self.active = target
    return true
end

return Desktop
