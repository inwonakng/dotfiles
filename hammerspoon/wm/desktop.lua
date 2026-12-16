local Workspace = require("wm.workspace")
local Desktop = {}
Desktop.__index = Desktop
Desktop.names = "0123456789ABCGIMNOPQRSTUVWXY"

function Desktop.new()
    local self = setmetatable({ spaces = {}, displays = {} }, Desktop)
    for name in Desktop.names:gmatch(".") do self.spaces[name] = Workspace.new(name) end
    return self
end

function Desktop:displayFor(space)
    for _, display in ipairs(self.displays) do
        if display.space == space then return display end
    end
end

-- Workspace names are global. Keep surviving screens' assignments on hotplug;
-- unplugged workspaces stay in the pool and can be recalled on any display.
function Desktop:update(screens, main)
    if #screens == 0 then return end
    local known = {}
    for _, display in ipairs(self.displays) do known[display.id] = display end
    self.displays = {}
    local active, primary
    for _, display in ipairs(screens) do
        local old = known[display.id]
        if old then display.space, display.previous = old.space, old.previous end
        if old and old == self.active then active = display end
        if display.id == main then primary = display end
        table.insert(self.displays, display)
    end
    table.sort(self.displays, function(a, b)
        if a.area.x == b.area.x then return a.area.y < b.area.y end
        return a.area.x < b.area.x
    end)
    self.active = active or primary or self.displays[1]
    for _, display in ipairs(self.displays) do
        if not display.space then
            for name in Desktop.names:gmatch(".") do
                if not self:displayFor(self.spaces[name]) then display.space = self.spaces[name]; break end
            end
        end
    end
end

function Desktop:show(space)
    local display = self:displayFor(space)
    if display then
        self.active = display
    else
        display = self.active
        display.previous, display.space = display.space, space
    end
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
    if source == target then return false end
    source.previous, target.previous = source.space, target.space
    source.space, target.space = target.space, source.space
    self.active = target
    return true
end

return Desktop
