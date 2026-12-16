-- Leaves share window items with the scrolling strip, but neither layout
-- changes the other's order or sizes. Only membership changes affect both.
local layout = require("wm.config").layout
local Bsp = {}
Bsp.__index = Bsp

local function leaf(item)
    item.leaf = { item = item }
    return item.leaf
end

local function split(first, second, axis, ratio)
    local node = { first = first, second = second, axis = axis, ratio = ratio or layout.bsp.ratio }
    first.parent, second.parent = node, node
    return node
end

-- On the first switch, keep strip order and avoid a chain of tiny splits.
function Bsp.new(columns)
    local items = {}
    for _, column in ipairs(columns) do
        for _, item in ipairs(column) do table.insert(items, item) end
    end
    local function build(lo, hi)
        if lo > hi then return end
        if lo == hi then return leaf(items[lo]) end
        local mid = (lo + hi) // 2
        return split(build(lo, mid), build(mid + 1, hi))
    end
    return setmetatable({ root = build(1, #items) }, Bsp)
end

-- Bind saved leaves only after Layout has checked the window's identity.
-- An absent or late AX window takes no space and isn't saved as a hole.
function Bsp.restore(tree)
    local self = setmetatable({ pending = {} }, Bsp)
    local function restore(node)
        if node.id then
            local slot = {}
            self.pending[node.id] = slot
            return slot
        end
        return split(restore(node.first), restore(node.second), node.axis, node.ratio)
    end
    if tree then self.root = restore(tree) end
    return self
end

local function capture(node)
    if not node then return end
    if node.item then return { id = node.item.id } end
    if not node.first then return end
    local first, second = capture(node.first), capture(node.second)
    if not first or not second then return first or second end
    return { first = first, second = second, axis = node.axis, ratio = node.ratio }
end

function Bsp:capture()
    return capture(self.root)
end

local function live(node)
    if node.item then return not node.item.inactive end
    return node.first and (live(node.first) or live(node.second))
end

local function replace(self, parent, old, new)
    if not parent then self.root = new
    elseif parent.first == old then parent.first = new
    else parent.second = new end
    if new then new.parent = parent end
end

function Bsp:add(item, anchor, restoring)
    local slot = restoring and self.pending and self.pending[item.id]
    if slot then
        self.pending[item.id] = nil
        slot.item, item.leaf = item, slot
        return
    end
    local target = anchor and anchor.leaf or self.root
    local added = leaf(item)
    if not target then self.root = added; return end
    local parent = target.parent
    replace(self, parent, target, split(target, added))
end

function Bsp:remove(item)
    local node = item.leaf
    item.leaf = nil
    local parent = node.parent
    if not parent then self.root = nil; return end
    local sibling = parent.first == node and parent.second or parent.first
    replace(self, parent.parent, parent, sibling)
    return sibling
end

-- Consecutive splits on one axis form a row or column. An invisible
-- sibling keeps its slot but doesn't create a group boundary.
local function visibleParent(node)
    while node.parent do
        local parent = node.parent
        local sibling = parent.first == node and parent.second or parent.first
        if live(sibling) then return parent end
        node = parent
    end
end

local function group(node, axis)
    local parent = visibleParent(node)
    while parent and parent.axis == axis do
        node, parent = parent, visibleParent(parent)
    end
    return node
end

-- Count a perpendicular group as one tile. With no axis, balance its
-- contents too; a local edit should leave unrelated dividers alone.
local function distribute(node, axis, shares)
    if not node.first then return 1 end
    if not live(node.first) then return distribute(node.second, axis, shares) end
    if not live(node.second) then return distribute(node.first, axis, shares) end
    if axis and node.axis ~= axis then return 1 end
    local a, leftAxis = distribute(node.first, axis, shares)
    local b, rightAxis = distribute(node.second, axis, shares)
    if leftAxis ~= node.axis then a = 1 end
    if rightAxis ~= node.axis then b = 1 end
    shares[node] = a / (a + b)
    return a + b, node.axis
end

-- Resolve a new split once, when the display and the tile's actual aspect
-- ratio are known. Moving the workspace between screens won't rotate it.
function Bsp:frames(area, shares)
    local frames = {}
    local function visit(node, frame)
        if node.item then
            if not node.item.inactive then frames[node.item] = frame end
            return
        end
        if not node.first then return end
        if not live(node.first) then return visit(node.second, frame) end
        if not live(node.second) then return visit(node.first, frame) end
        node.axis = node.axis or (frame.w >= frame.h and "x" or "y")
        local pos, size = node.axis, node.axis == "x" and "w" or "h"
        local first = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
        local second = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
        local gap = math.min(layout.gap, math.max(0, frame[size] - 2))
        local span = frame[size] - gap
        if shares and shares[node] and span >= 2 then
            -- Include internal gaps in each group's share, then store the
            -- ordinary divider ratio used by resize and saved layouts.
            local pixels = math.floor((frame[size] + gap) * shares[node] + 0.5) - gap
            node.ratio = math.max(1, math.min(span - 1, pixels)) / span
        end
        first[size] = math.max(1, math.min(span - 1, math.floor(span * node.ratio + 1e-9)))
        second[size] = math.max(1, span - first[size])
        second[pos] = frame[pos] + frame[size] - second[size]
        visit(node.first, first)
        visit(node.second, second)
    end
    if self.root then visit(self.root, area) end
    return frames
end

-- Only an adjacent tile across the requested edge qualifies. Prefer the
-- one nearest the middle of that edge, with a stable top/left tie break.
function Bsp:neighbor(item, dx, dy, area)
    local frames = self:frames(area)
    local f = frames[item]
    local horizontal = dx ~= 0
    local pos, size = horizontal and "x" or "y", horizontal and "w" or "h"
    local cross, length = horizontal and "y" or "x", horizontal and "h" or "w"
    local best, distance, offset, start
    for other, g in pairs(frames) do
        local gap = dx + dy > 0 and g[pos] - f[pos] - f[size] or f[pos] - g[pos] - g[size]
        if gap >= 0 and g[cross] < f[cross] + f[length] and f[cross] < g[cross] + g[length] then
            local delta = math.abs(g[cross] + g[length] / 2 - f[cross] - f[length] / 2)
            if not best or gap < distance or (gap == distance and (delta < offset
                or (delta == offset and g[cross] < start))) then
                best, distance, offset, start = other, gap, delta, g[cross]
            end
        end
    end
    return best
end

function Bsp:balance(area)
    if not self.root then return end
    self:frames(area) -- Resolve automatic split axes before counting groups.
    local shares = {}
    distribute(self.root, nil, shares)
    self:frames(area, shares)
end

local function relocate(self, item, target, axis, before, area)
    local source = visibleParent(item.leaf)
    local oldParent = item.leaf.parent
    local remaining = self:remove(item)
    if target == oldParent then target = remaining end
    local parent = target.parent
    local first, second = target, leaf(item)
    if before then first, second = second, first end
    local added = split(first, second, axis)
    replace(self, parent, target, added)

    local shares = {}
    if live(remaining) then distribute(group(remaining, source.axis), source.axis, shares) end
    distribute(group(added, axis), axis, shares)
    self:frames(area, shares)
end

function Bsp:join(item, dx, dy, area)
    local other = self:neighbor(item, dx, dy, area)
    if not other then return end
    local axis = dx ~= 0 and "y" or "x"
    relocate(self, item, group(other.leaf, axis), axis, false, area)
end

-- An edge belongs to the nearest ancestor split facing that direction.
local function divider(item, dx, dy)
    local node = item.leaf
    while node and node.parent do
        local parent = node.parent
        local first = parent.first == node
        local sibling = first and parent.second or parent.first
        if live(sibling) and parent.axis == (dx ~= 0 and "x" or "y")
            and first == (dx + dy > 0) then return parent end
        node = parent
    end
end

-- Moving past a row's last tile can still step out of an enclosing stack.
local function outerStack(row, cross)
    local stack = group(row, cross)
    if stack ~= row then return stack end
end

function Bsp.canStepOut(item, dx)
    local axis, cross = dx ~= 0 and "x" or "y", dx ~= 0 and "y" or "x"
    return outerStack(group(item.leaf, axis), cross) ~= nil
end

function Bsp:move(item, dx, dy, area)
    local other = self:neighbor(item, dx, dy, area)
    local axis, cross = dx ~= 0 and "x" or "y", dx ~= 0 and "y" or "x"
    local before = dx + dy < 0
    local row = group(item.leaf, axis)
    if other and row == group(other.leaf, axis) then
        item.leaf, other.leaf = other.leaf, item.leaf
        item.leaf.item, other.leaf.item = item, other
        return
    end
    if other then
        local boundary = divider(item, dx, dy)
        if group(other.leaf, axis) ~= group(boundary, axis) then
            -- Enter the adjacent stack next to the tile across this edge.
            return relocate(self, item, other.leaf, cross, before, area)
        end
    end

    -- Step out of the enclosing stack, but stay inside its parent layout.
    local stack = outerStack(row, cross)
    if not stack then return end
    relocate(self, item, stack, axis, before, area)
end

-- Split the whole remaining layout, even when the tile already touches
-- the requested edge. Keep a resized outer strip intact on repeated presses.
function Bsp:canExtract(item, dx, dy)
    if not visibleParent(item.leaf) then return false end
    local axis = dx ~= 0 and "x" or "y"
    local before = dx + dy < 0
    local edge = before and self.root.first or self.root.second
    return self.root.axis ~= axis or edge ~= item.leaf
end

function Bsp:extract(item, dx, dy)
    if not self:canExtract(item, dx, dy) then return end
    local axis = dx ~= 0 and "x" or "y"
    local before = dx + dy < 0
    self:remove(item)
    local first, second = self.root, leaf(item)
    if before then first, second = second, first end
    self.root = split(first, second, axis)
end

function Bsp.hasSplit(item)
    return visibleParent(item.leaf) ~= nil
end

function Bsp.rotate(item)
    local node = item.leaf and visibleParent(item.leaf)
    if node then node.axis = node.axis == "x" and "y" or "x" end
end

function Bsp.resizeTarget(item, dx, dy, step)
    local node = divider(item, dx, dy)
    if not node then return end
    local ratio = math.max(layout.bsp.minRatio, math.min(layout.bsp.maxRatio, node.ratio + (dx + dy) * step))
    if math.abs(ratio - node.ratio) > 1e-9 then return node, ratio end
end

function Bsp.resize(item, dx, dy, step, original)
    local node, ratio = Bsp.resizeTarget(item, dx, dy, step)
    if not node then return end
    original[node] = original[node] or node.ratio
    node.ratio = ratio
end

return Bsp
