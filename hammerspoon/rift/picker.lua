-- Rift supplies membership; the overlay delegates selection to the native focus
-- path and never activates an app while cycling. Card-sized previews are cached
-- across invocations and refreshed on each open by a helper process, so input
-- never waits on a capture. Cards show the cached preview or icon meanwhile.
require("hs.canvas")
require("hs.eventtap")
require("hs.keycodes")
require("hs.image")
require("hs.screen")
require("hs.styledtext")
require("hs.timer")
require("hs.logger")
local Capture = require("rift.window-capture")
local Picker = {}
Picker.__index = Picker
local log = hs.logger.new("rift-picker", "info")
local previewH, baseCardH, minCardW, maxCardW, gap, padding = 110, 148, 80, 300, 8, 10
-- A decoded preview is ~0.3 MB at 2x; bound the total across workspaces.
local cacheLimit = 32
local headerH, footerH, maxRows = 30, 22, 4
local redrawInterval = 0.15
local navigation = {
    [hs.keycodes.map.h] = { -1, 0 }, [hs.keycodes.map.l] = { 1, 0 },
    [hs.keycodes.map.j] = { 0, 1 }, [hs.keycodes.map.k] = { 0, -1 },
    [hs.keycodes.map.delete] = { 0, 0 }, -- Clear digits without moving the highlight.
}
for digit = 0, 9 do navigation[hs.keycodes.map[tostring(digit)]] = { digit = digit } end

local function navigationModifiers(flags, allWindows)
    return flags.cmd and not flags.alt and (not flags.ctrl or allWindows)
end

local function navigationMove(code, flags)
    local move = navigation[code]
    if move and move.digit and flags.shift then return nil end
    return move
end

local function packRows(entries, maxWidth)
    local rows, positions = { { items = {}, width = 0 } }, {}
    for index, entry in ipairs(entries) do
        -- Use Rift's opening geometry, not asynchronously arriving snapshots,
        -- so cards don't change width or jump between rows while cycling.
        local size = entry.window.frame and entry.window.frame.size
        local ratio = size and size.width > 0 and size.height > 0 and size.width / size.height or 208 / previewH
        -- Keep extreme portrait/wide windows usable without dominating a row.
        local width = math.min(maxWidth, math.max(minCardW, math.min(maxCardW, math.floor(previewH * ratio + 0.5))))
        local row = rows[#rows]
        local spacing = #row.items > 0 and gap or 0
        if #row.items > 0 and row.width + spacing + width > maxWidth then
            row = { items = {}, width = 0 }
            table.insert(rows, row)
            spacing = 0
        end
        positions[index] = { width = width, offset = row.width + spacing, row = #rows }
        table.insert(row.items, index)
        row.width = row.width + spacing + width
    end
    return rows, positions
end

local function arrange(session)
    local screen = hs.screen.mainScreen():frame()
    local layout = session.layout
    if layout and layout.screenW == screen.w and layout.screenH == screen.h then return layout end
    local availableWidth = screen.w - padding * 2 - 24
    local comfortableWidth = math.min(856, availableWidth)
    local cardH = baseCardH + (session.allWindows and 16 or 0)
    local rowLimit = math.max(1, math.min(maxRows,
        math.floor((screen.h - headerH - footerH - 24 + gap) / (cardH + gap))))
    local entries = session.snapshot.entries
    local rows, positions = packRows(entries, comfortableWidth)
    if #rows > rowLimit and comfortableWidth < availableWidth then
        rows, positions = packRows(entries, availableWidth)
    end
    local pages = {}
    for rowIndex, row in ipairs(rows) do
        local pageIndex = math.floor((rowIndex - 1) / rowLimit) + 1
        local page = pages[pageIndex] or { rows = {}, width = 0 }
        pages[pageIndex] = page
        table.insert(page.rows, rowIndex)
        page.width = math.max(page.width, row.width + padding * 2)
        row.page = pageIndex
    end
    for _, page in ipairs(pages) do
        page.height = #page.rows * (cardH + gap) - gap + headerH + footerH
        for rowNumber, rowIndex in ipairs(page.rows) do
            local row = rows[rowIndex]
            for _, index in ipairs(row.items) do
                local position = positions[index]
                position.page = row.page
                position.x = (page.width - row.width) / 2 + position.offset
                position.y = headerH + (rowNumber - 1) * (cardH + gap)
                -- Screen-relative horizontal centre, also comparable across pages.
                position.center = position.x + position.width / 2 - page.width / 2
            end
        end
    end
    layout = { rows = rows, positions = positions, pages = pages, cardH = cardH,
        screenW = screen.w, screenH = screen.h }
    session.layout = layout
    return layout
end

local function moveSelection(session, move)
    if move.digit then
        session.digits = (session.digits or "") .. move.digit
        local index = tonumber(session.digits)
        if session.snapshot.entries[index] then session.selected = index end
        return
    end
    session.digits = nil
    local horizontal, vertical = move[1], move[2]
    if vertical == 0 then
        session.selected = (session.selected - 1 + horizontal) % #session.snapshot.entries + 1
    else
        local layout = arrange(session)
        local current = layout.positions[session.selected]
        local row = layout.rows[(current.row - 1 + vertical) % #layout.rows + 1]
        local closest, distance = session.selected, math.huge
        for _, index in ipairs(row.items) do
            local delta = math.abs(layout.positions[index].center - current.center)
            if delta < distance then closest, distance = index, delta end
        end
        session.selected = closest
    end
end

function Picker.new(request, select)
    local self = setmetatable({ request = request, select = select, pressed = {},
        previews = {}, cached = 0, clock = 0 }, Picker)
    self.capturer = Capture.new(function(id, image) self:captured(id, image) end)
    return self
end

function Picker:remember(id, image)
    self.clock = self.clock + 1
    if not self.previews[id] then self.cached = self.cached + 1 end
    self.previews[id] = { image = image, used = self.clock }
    while self.cached > cacheLimit do
        local oldest, used = nil, math.huge
        for key, cached in pairs(self.previews) do
            if cached.used < used then oldest, used = key, cached.used end
        end
        self.previews[oldest] = nil
        self.cached = self.cached - 1
    end
end

local function elapsedMs(session)
    return (hs.timer.absoluteTime() - session.openedAt) / 1e6
end

function Picker:cancel(reason)
    if self.session then
        log.i(("closed reason=%s visible=%s elapsed=%.0fms"):format(reason,
            tostring(self.canvas ~= nil), elapsedMs(self.session)))
    end
    -- Captures already running still refresh the cache for the next open.
    if self.session and self.session.requestedFirst then self.capturer:request({}, 0, 0, 1) end
    self.session = nil
    if self.keys then self.keys:stop(); self.keys = nil end
    if self.release then self.release:stop(); self.release = nil end
    if self.redraw then self.redraw:stop(); self.redraw = nil end
    if self.canvas then self.canvas:delete(); self.canvas = nil end
end

function Picker:finish(reason)
    local session = self.session
    if not session then return end
    -- A quick Cmd-Tab can finish before the asynchronous Rift query returns.
    -- Retain the cycle count, but never flash the overlay after Command is up.
    if not session.snapshot then
        session.released = true
        session.releaseReason = session.releaseReason or reason
        return
    end
    local entry = session.snapshot.entries[tonumber(session.digits) or session.selected]
    self:cancel(session.releaseReason or reason)
    if entry then self.select(entry, session.snapshot) end
end

local function text(value, x, y, w, h, size, color, alignment)
    return {
        type = "text", text = value, textFont = ".AppleSystemUIFont", textSize = size,
        textColor = color or { white = 0.95 }, textAlignment = alignment or "left",
        textLineBreak = "truncateTail", frame = { x = x, y = y, w = w, h = h },
    }
end

local function appendPill(canvas, elements, label)
    local bounds = label.frame
    local insetX, insetY = 6, 2
    local styled = hs.styledtext.new(label.text, { font = { name = label.textFont, size = label.textSize } })
    local size = canvas:minimumTextSize(styled)
    local w = math.min(bounds.w, math.max(bounds.h, math.ceil(size.w) + insetX * 2))
    local x = bounds.x
    if label.textAlignment == "right" then
        x = x + bounds.w - w
    elseif label.textAlignment == "center" then
        x = x + (bounds.w - w) / 2
    end
    local radius = bounds.h / 2
    table.insert(elements, { type = "rectangle", action = "fill", fillColor = { white = 0.08, alpha = 0.9 },
        roundedRectRadii = { xRadius = radius, yRadius = radius },
        frame = { x = x, y = bounds.y, w = w, h = bounds.h } })
    label.frame = { x = x + insetX, y = bounds.y + insetY,
        w = w - insetX * 2, h = bounds.h - insetY * 2 }
    table.insert(elements, label)
    return w
end

function Picker:draw()
    local session = self.session
    if not session or not session.snapshot or session.released then return end
    -- This draw includes every preview received so far.
    if self.redraw then self.redraw:stop(); self.redraw = nil end
    local entries = session.snapshot.entries
    local screen = hs.screen.mainScreen():frame()
    local layout = arrange(session)
    local page = layout.pages[layout.positions[session.selected].page]
    local firstRow, lastRow = layout.rows[page.rows[1]], layout.rows[page.rows[#page.rows]]
    local first, last = firstRow.items[1], lastRow.items[#lastRow.items]
    local width, height = page.width, page.height
    local frame = { x = screen.x + (screen.w - width) / 2,
        y = screen.y + (screen.h - height) / 2, w = width, h = height }
    if not self.canvas then
        self.canvas = assert(hs.canvas.new(frame))
        self.canvas:level("overlay"):behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
    else
        self.canvas:frame(frame)
    end
    local name = session.snapshot.name
    local heading = session.allWindows and "All windows" or (width < 240 and name or "Workspace " .. name)
    local elements = {}
    local contentW = width - padding * 2
    local headingW = contentW
    local headerY, headerPillH = 4, headerH - 8
    if not session.allWindows or width >= 160 then
        local countW = appendPill(self.canvas, elements,
            text(session.selected .. " / " .. #entries, width / 2, headerY, contentW / 2, headerPillH,
                11, { white = 0.65 }, "right"))
        headingW = headingW - countW - gap
    end
    appendPill(self.canvas, elements, text(heading, padding, headerY, headingW, headerPillH, 12))
    local invalid = session.digits and not entries[tonumber(session.digits)]
    local hint = width < 240 and "hjkl · Tab · Esc" or "hjkl / Tab to move · Esc to cancel"
    appendPill(self.canvas, elements,
        text(invalid and ("No window " .. session.digits) or hint,
            padding, height - footerH + 2, contentW, footerH - 4, 10, { white = 0.6 }, "center"))
    for index = first, last do
        local entry = entries[index]
        local position = layout.positions[index]
        local x, y, cardW = position.x, position.y, position.width
        local selected = not invalid and index == session.selected
        local cardFrame = { x = x, y = y, w = cardW, h = layout.cardH }
        local corners = { xRadius = 8, yRadius = 8 }
        table.insert(elements, {
            type = "rectangle", action = "fill", fillColor = { white = selected and 0.22 or 0.13 },
            roundedRectRadii = corners, frame = cardFrame,
        })
        if entry.preview then
            local size = entry.preview:size()
            local scale = math.max(cardW / size.w, previewH / size.h)
            -- Fill edge-to-edge without stretching. Keep the window's top edge
            -- visible, crop overflow, and clip the image to the card's corners.
            table.insert(elements, { type = "rectangle", action = "clip",
                roundedRectRadii = corners, frame = cardFrame })
            table.insert(elements, { type = "rectangle", action = "clip",
                frame = { x = x, y = y, w = cardW, h = previewH } })
            table.insert(elements, { type = "image", image = entry.preview, imageScaling = "scaleProportionally",
                frame = { x = x + (cardW - size.w * scale) / 2, y = y, w = size.w * scale, h = size.h * scale } })
            table.insert(elements, { type = "resetClip" })
        elseif entry.icon then
            table.insert(elements, { type = "image", image = entry.icon,
                frame = { x = x + (cardW - 48) / 2, y = y + (previewH - 48) / 2, w = 48, h = 48 } })
        else
            table.insert(elements, text("Preview unavailable", x + 8, y + 47, cardW - 16, 20,
                11, { white = 0.5 }, "center"))
        end
        if entry.icon then
            table.insert(elements, { type = "image", image = entry.icon,
                frame = { x = x + 7, y = y + previewH + 8, w = 22, h = 22 } })
        end
        table.insert(elements, text(entry.window.app_name or "Window", x + 35, y + previewH + 3, cardW - 42, 17, 11))
        local title = entry.window.title
        table.insert(elements, text(title and title ~= "" and title or "Untitled", x + 35, y + previewH + 19,
            cardW - 42, 16, 10, { white = 0.65 }))
        if entry.workspaceName then
            table.insert(elements, text(entry.workspaceName, x + 7, y + previewH + 35,
                cardW - 14, 16, 10, { hex = "#8ab4f8" }))
        end
        appendPill(self.canvas, elements, text(tostring(index), x + 5, y + 5, cardW - 10, 20, 12))
        -- Outline last so the preview never covers the selection highlight.
        table.insert(elements, { type = "rectangle", action = "stroke",
            strokeColor = selected and { hex = "#8ab4f8" } or { white = 0.25 },
            strokeWidth = selected and 2 or 1, roundedRectRadii = corners, frame = cardFrame })
    end
    self.canvas:replaceElements(table.unpack(elements)):show()
    self.drawnAt = hs.timer.secondsSinceEpoch()
    session.first, session.last = first, last
end

-- Ask the helper for fresh previews of the visible page, once per page shown.
function Picker:requestCaptures()
    local session = self.session
    if not session or not session.snapshot or session.released then return end
    if session.requestedFirst == session.first then return end
    session.requestedFirst = session.first
    local ids = {}
    for index = session.first, session.last do
        local entry = session.snapshot.entries[index]
        if not entry.received then table.insert(ids, entry.window.window_server_id) end
    end
    local mode = hs.screen.mainScreen():currentMode()
    self.capturer:request(ids, minCardW, previewH, mode and mode.scale or 2)
end

function Picker:captured(id, image)
    if image then self:remember(id, image) end
    local session = self.session
    if not session or not session.snapshot then return end
    local visible = false
    for index, entry in ipairs(session.snapshot.entries) do
        if entry.window.window_server_id == id then
            -- Uncapturable windows (protected, minimized, hidden) keep the last
            -- cached preview, or their icon if there never was one.
            entry.received = true
            if image then
                entry.preview = image
                visible = visible or (index >= session.first and index <= session.last)
            end
        end
    end
    if visible and not self.redraw then
        -- Results arrive every ~30 ms and a full redraw costs about that much
        -- on the main thread. Batch them so input stays responsive meanwhile.
        local wait = math.max(0, redrawInterval - (hs.timer.secondsSinceEpoch() - (self.drawnAt or 0)))
        self.redraw = hs.timer.doAfter(wait, function()
            self.redraw = nil
            self:draw()
        end)
    end
end

function Picker:navigate(move)
    local session = self.session
    if not session or session.released then return end
    if session.snapshot then
        moveSelection(session, move)
        self:draw()
        self:requestCaptures()
    else
        table.insert(session.moves, move)
    end
end

function Picker:step(direction, allWindows)
    local session = self.session
    if session and session.released then self:cancel("new-chord-before-snapshot"); session = nil end
    if session then
        if not session.snapshot then log.i("Tab intercepted while waiting for Rift") end
        self:navigate({ direction, 0 })
        return
    end
    session = { direction = direction, moves = {}, allWindows = allWindows, openedAt = hs.timer.absoluteTime() }
    self.session = session
    log.i("Tab intercepted scope=" .. (allWindows and "global" or "workspace"))
    local types = hs.eventtap.event.types
    self.keys = hs.eventtap.new({ types.keyDown, types.flagsChanged,
        types.leftMouseDown, types.rightMouseDown, types.otherMouseDown }, function(event)
        if event:getType() == types.flagsChanged then
            if not event:getFlags().cmd then self:finish("command-release-event") end
        elseif event:getType() == types.keyDown then
            local code = event:getKeyCode()
            if code == hs.keycodes.map.escape then self:cancel("escape"); return true end
            local flags = event:getFlags()
            -- The persistent shortcut tap owns navigation, including key-up
            -- suppression. Leave those events for it rather than cancelling.
            if code ~= hs.keycodes.map.tab
                and not (navigationMove(code, flags) and navigationModifiers(flags, session.allWindows)) then
                self:cancel("other-key")
            end
        else
            self:cancel("mouse-down")
        end
        return false
    end):start()
    if not self.keys:isEnabled() then
        self:cancel("session-tap-start-failed")
        log.e("Cannot monitor picker input; check Hammerspoon Accessibility permission")
        return
    end
    -- Also detect Command release if macOS drops a flagsChanged event. Stop
    -- instead of stealing focus if the input tap itself becomes unavailable.
    self.release = hs.timer.doEvery(0.02, function()
        if not self.keys:isEnabled() then self:cancel("session-tap-disabled"); return end
        if not hs.eventtap.checkKeyboardModifiers().cmd then self:finish("command-release-poll") end
    end)
    self.request(session.allWindows, function(snapshot, reason)
        if self.session ~= session then return end
        if not snapshot then self:cancel(reason); return end
        if #snapshot.entries == 0 then self:cancel("no-windows"); return end
        session.snapshot = snapshot
        for _, entry in ipairs(snapshot.entries) do
            local cached = self.previews[entry.window.window_server_id]
            if cached then
                self.clock = self.clock + 1
                cached.used = self.clock
                entry.preview = cached.image
            end
        end
        local origin = (snapshot.firstIsFocused or session.direction < 0) and 0 or -1
        session.selected = (origin + session.direction) % #snapshot.entries + 1
        for _, move in ipairs(session.moves) do moveSelection(session, move) end
        session.moves = nil
        if session.released or not hs.eventtap.checkKeyboardModifiers().cmd then
            self:finish("command-up-at-snapshot")
        else
            self:draw()
            log.i(("shown elapsed=%.0fms"):format(elapsedMs(session)))
            self:requestCaptures()
        end
    end)
end

function Picker:start()
    if self.shortcut then return end
    -- macOS reserves Cmd-Tab, so Carbon hotkey registration fails. Consume the
    -- actual Tab events before Dock sees them instead of using hs.hotkey.
    local types = hs.eventtap.event.types
    self.shortcut = hs.eventtap.new({ types.keyDown, types.keyUp }, function(event)
        local code = event:getKeyCode()
        if event:getType() == types.keyUp then
            if self.pressed[code] then self.pressed[code] = nil; return true end
            return false
        end
        local flags = event:getFlags()
        local session = self.session and not self.session.released and self.session
        local tab = code == hs.keycodes.map.tab
        local allowCtrl = (session and session.allWindows) or (tab and not session)
        if not navigationModifiers(flags, allowCtrl) then return false end
        -- Ctrl sets the scope at open; releasing it never changes the current session.
        if tab then
            self.pressed[code] = true
            self:step(flags.shift and -1 or 1, flags.ctrl == true)
            return true
        end
        local move = navigationMove(code, flags)
        if move and session then
            self.pressed[code] = true
            if move.digit and event:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0 then
                return true
            end
            self:navigate(move)
            return true
        end
        return false
    end):start()
    if not self.shortcut:isEnabled() then
        self.shortcut:stop()
        self.shortcut = nil
        error("Cannot intercept Cmd-Tab; check Hammerspoon Accessibility permission")
    end
    -- Launch (and compile, if needed) now so the first open gets live previews.
    self.capturer:start()
end

function Picker:stop()
    self:cancel("picker-stop")
    if self.shortcut then self.shortcut:stop(); self.shortcut = nil end
    self.capturer:stop()
    self.pressed = {}
    self.previews, self.cached = {}, 0
end

function Picker:status()
    local session = self.session
    local snapshot = session and session.snapshot
    local ids, previews = {}, 0
    for _, entry in ipairs(snapshot and snapshot.entries or {}) do
        table.insert(ids, entry.window.window_server_id)
        if entry.preview then previews = previews + 1 end
    end
    return { active = session ~= nil, visible = self.canvas ~= nil,
        enabled = self.shortcut ~= nil and self.shortcut:isEnabled(),
        allWindows = session and session.allWindows, workspace = snapshot and snapshot.workspace,
        windows = ids, previews = previews, cached = self.cached,
        selected = session and session.selected }
end

return Picker
