local Overlay = require("overlay")
local Bsp = require("wm.bsp")
local Desktop = require("wm.desktop")
local layout = require("wm.config").layout
local Hud = {}
local identification
local canvas, dismiss
local text, blue = Overlay.text, Overlay.blue
local muted, dim = { white = 0.66 }, { white = 0.43 }
local directions = {
    { "h", -1, 0, "left" }, { "j", 0, 1, "bottom" },
    { "k", 0, -1, "top" }, { "l", 1, 0, "right" },
}
Hud.directions = directions

function Hud.hide()
    if identification then
        identification.keys:delete()
        for _, panel in ipairs(identification) do panel:delete() end
        identification = nil
    end
    if dismiss then dismiss:stop(); dismiss = nil end
    if canvas then canvas:delete(); canvas = nil end
end

local function panel(area, w, h, title, status, footer, bottom)
    local frame = { x = area.x + (area.w - w) / 2, w = w, h = h,
        y = area.y + (bottom and area.h - h - 18 or (area.h - h) / 2) }
    if canvas then canvas:frame(frame) else canvas = Overlay.new(frame) end
    local elements = {}
    Overlay.pill(canvas, elements, text(title, 0, 0, w / 2, 22, 12))
    Overlay.pill(canvas, elements, text(status, w / 2, 0, w / 2, 22, 11, muted, "right"))
    Overlay.pill(canvas, elements, text(footer, 0, h - 19, w, 19, 11, muted, "center"))
    return elements
end

local function card(elements, x, y, w, h)
    local frame = { x = x, y = y, w = w, h = h }
    table.insert(elements, Overlay.card(frame, false))
    table.insert(elements, Overlay.card(frame, false, true))
end

function Hud.identify(displays)
    local keys = hs.hotkey.modal.new()
    identification = { keys = keys }
    keys:bind({}, "escape", Hud.hide)
    for i, display in ipairs(displays) do
        local function copy()
            local copied = hs.pasteboard.setContents(display.id)
            Hud.hide()
            Overlay.notice(copied and ("Copied display " .. i .. " UUID") or "Could not copy UUID")
        end
        local key = i <= 10 and tostring(i % 10)
        if key then keys:bind({}, key, copy) end
        local area, w, h = display.area, 420, 166
        local panel = Overlay.new({ x = area.x + (area.w - w) / 2, y = area.y + (area.h - h) / 2, w = w, h = h })
        table.insert(identification, panel)
        local elements = {}
        card(elements, 1, 1, w - 2, h - 2)
        local function label(value, y, size, color)
            table.insert(elements, text(value, 10, y, w - 20, size + 8, size, color, "center"))
        end
        label(tostring(i), 8, 32, blue)
        label(display.name, 50, 17)
        local size = string.format("%.0fx%.0f", display.full.w, display.full.h)
        label((display.alias or "Unconfigured") .. " · " .. size, 75, 13, muted)
        label(display.id, 101, 15, blue)
        elements[#elements].trackMouseUp = true
        label((key and ("Press " .. key .. " or click") or "Click") .. " UUID to copy · Esc to cancel", 136, 12, muted)
        panel:mouseCallback(function(_, event) if event == "mouseUp" then copy() end end)
        panel:replaceElements(table.unpack(elements)):show()
    end
    keys:enter()
end

local function box(elements, x, y, w, h, color, radius)
    table.insert(elements, { type = "rectangle", action = "fill", fillColor = color,
        roundedRectRadii = { xRadius = radius, yRadius = radius }, frame = { x = x, y = y, w = w, h = h } })
end

local function keys(elements, right, y, chord, enabled, available)
    for i = #chord, 1, -1 do
        local key = chord[i]
        local active = available and available[key]
        local disabled = enabled == false or (available and available[key] == false)
        local w = math.max(22, utf8.len(key) * 7 + 10)
        right = right - w
        box(elements, right, y, w, 21, active and { hex = "#334764" } or { white = disabled and 0.17 or 0.26 }, 5)
        table.insert(elements, text(key, right, y + 2, w, 18, 12, disabled and dim or active and blue, "center"))
        right = right - 4
    end
end

local function miniature(elements, frames, item, area, y, edges)
    local selected
    for tile, frame in pairs(frames) do
        local x = 15 + (frame.x - area.x) / area.w * 96
        local top = y + (frame.y - area.y) / area.h * 60
        local w, h = math.max(1, frame.w / area.w * 96 - 2), math.max(1, frame.h / area.h * 60 - 2)
        box(elements, x, top, w, h, tile == item and { hex = "#34445b" } or { white = 0.27 }, 3)
        if tile == item then selected = { x, top, w, h } end
    end
    if not selected then return end
    local x, top, w, h = table.unpack(selected)
    if edges.left then box(elements, x - 1, top, 3, h, blue, 1) end
    if edges.right then box(elements, x + w - 2, top, 3, h, blue, 1) end
    if edges.top then box(elements, x, top - 1, w, 3, blue, 1) end
    if edges.bottom then box(elements, x, top + h - 2, w, 3, blue, 1) end
end

function Hud.resize(display, item)
    local space, area = display.space, display.area
    local bsp = space.mode == "bsp"
    local rows, edges = {}, {}
    local frames = bsp and space.bsp:frames(area)
    local width = bsp and frames[item].w / area.w or item.column.width
    if bsp then
        for _, direction in ipairs(directions) do
            local key, dx, dy, edge = table.unpack(direction)
            if Bsp.resizeTarget(item, dx, dy, layout.resizeStep) then
                edges[edge] = true
                table.insert(rows, { "Expand " .. (dy < 0 and "up" or dy > 0 and "down" or edge), { key:upper() } })
            end
            if Bsp.resizeTarget(item, dx, dy, -layout.resizeStep) then
                edges[edge] = true
                table.insert(rows, { "Shrink from " .. edge, { "Shift", key:upper() } })
            end
        end
    else
        rows = { { "Narrower", { "H" }, width > layout.scrolling.minWidth + 1e-6 },
            { "Wider", { "L" }, width < layout.scrolling.maxWidth - 1e-6 } }
    end
    local w, h = bsp and 352 or 224, math.max(82, #rows * 27 + 16)
    local status = string.format("%s · %.0f%% wide", bsp and "BSP" or "Scrolling", width * 100)
    local elements = panel(area, w, h + 52, "Resize · Workspace " .. space.name, status,
        "Return or Q to accept · Esc to cancel", true)
    card(elements, 1, 28, w - 2, h)
    if bsp then miniature(elements, frames, item, area, 28 + (h - 60) / 2, edges) end
    local x = bsp and 212 or 80
    if #rows == 0 then table.insert(elements, text("No adjustable edges", 132, 58, 200, 20, 13, muted)) end
    for i, row in ipairs(rows) do
        local y = 31 + (h - #rows * 27) / 2 + (i - 1) * 27
        keys(elements, x - 12, y, row[2], row[3])
        table.insert(elements, text(row[1], x, y + 2, w - x, 20, 13, row[3] == false and dim or nil))
    end
    canvas:replaceElements(table.unpack(elements)):show()
end

function Hud.guide(desktop)
    local display = desktop.active
    local space, area = display.space, display.area
    local item = space:latest()
    local bsp, tiled = space.mode == "bsp", item ~= nil and item.column ~= nil
    local mode = item and item.floating and "Floating" or bsp and "BSP" or "Scrolling"
    local status = item and (mode .. " · " .. (item.appName or "Window")) or "Empty workspace"
    local elements = panel(area, 600, 456, "Window manager · Workspace " .. space.name, status,
        "Use a shortcut to perform an action · Esc to dismiss")
    local x, y
    local function section(title, left, top, height)
        card(elements, left, top, 294, height)
        x, y = left + 13, top + 36
        table.insert(elements, text(title, x, top + 10, 260, 20, 13, blue))
    end
    local function row(label, chord, enabled, available)
        table.insert(elements, text(label, x, y + 2, 154, 20, 12, enabled == false and dim or nil))
        keys(elements, x + 268, y, chord, enabled, available)
        y = y + 28
    end
    local actions = { focus = {}, move = {}, join = {}, extract = {} }
    local anchor = space:latest(false)
    local split = bsp and anchor ~= nil and Bsp.hasSplit(anchor)
    for _, direction in ipairs(directions) do
        local key, dx, dy = table.unpack(direction)
        local possible = item and space:directions(item, dx, dy, area) or {}
        for name, available in pairs(actions) do available[key:upper()] = possible[name] or false end
    end
    section("Movement", 1, 28, 212)
    row("Focus", { "⌥", "H", "J", "K", "L" }, item ~= nil, actions.focus)
    row("Move", { "⌥", "⇧", "H", "J", "K", "L" }, tiled, actions.move)
    row("Join", { "⌥", "⌃", "H", "J", "K", "L" }, tiled, actions.join)
    if bsp then row("Extract", { "⌥", "⌃", "⇧", "H", "J", "K", "L" }, tiled, actions.extract) end
    table.insert(elements, text("Blue keys are available directions", x, y + 4, 260, 18, 11, muted))
    section("Layout", 305, 28, 212)
    row("Resize", { "⌥", "⌃", "R" }, tiled and not item.zoom and (not bsp or split))
    if bsp then
        row("Balance", { "⌥", "⌃", "B" }, split)
        row("Rotate split", { "⌥", "\\" }, tiled and split)
    else
        row("Reset column width", { "⌥", "⌃", "B" }, tiled)
        row("Detach row", { "⌥", "⌃", "E" }, tiled and #item.column > 1)
        row("Narrower / wider", { "⌥", "⇧", "-", "=" }, tiled)
    end
    row(item and item.zoom and "Unzoom" or "Zoom", { "⌥", "Z" }, item ~= nil)
    row("Toggle float", { "⌥", "⇧", "F" }, item ~= nil)
    section("Workspaces", 1, 248, 184)
    row("Switch", { "⌥", "ID" })
    row("Send window", { "⌥", "⇧", "ID" }, item ~= nil)
    row("Previous", { "⌥", "Tab" }, display.previous ~= nil)
    row("Switch display", { "⌥", "[", "]" }, #desktop.displays > 1)
    table.insert(elements, text("ID: " .. Desktop.names, x, y + 4, 268, 18, 11, muted))
    section("Modes & system", 305, 248, 184)
    row(bsp and "Scrolling" or "Scrolling · active", { "⌥", "⌃", "1" })
    row(bsp and "BSP · active" or "BSP", { "⌥", "⌃", "2" })
    row("Identify displays", { "⌥", "⌃", "D" })
    row("Reload config", { "⌥", "⌃", "⇧", "R" })
    row("Keybindings", { "⌥", "⇧", "/" })
    canvas:replaceElements(table.unpack(elements)):show()
end

function Hud.toggle(desktop)
    if dismiss then Hud.hide(); return end
    if identification then Hud.hide() end
    Hud.guide(desktop)
    local types = hs.eventtap.event.types
    dismiss = hs.eventtap.new({ types.keyDown, types.leftMouseDown, types.rightMouseDown }, function(event)
        if event:getType() ~= types.keyDown then Hud.hide(); return false end
        if event:getKeyCode() == hs.keycodes.map.escape then Hud.hide(); return true end
        if event:getFlags().cmd then Hud.hide() end
        return false
    end):start()
end

function Hud.refresh(desktop, resizing)
    if resizing then Hud.resize(desktop.active, resizing.item)
    elseif dismiss then Hud.guide(desktop) end
end

return Hud
