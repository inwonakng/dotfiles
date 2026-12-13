local servers = require("rex.servers")
local tree = require("rex.tree")
local Picker = {}
local appID = "com.superlogical.rex"
local state, watcher
local rowHeight = 26
local inputInset, inputPadding = 10, 8
local inputHeight = 16 + 2 * inputPadding
local resultsY = inputInset + inputHeight + 12
local text, muted, blue, gold = "#d7dbe7", "#98a2ba", "#91bdff", "#ffda80"

local statusColors = { error = "#ff8080", blocked = gold, working = blue, done = "#a6d189" }
local blinkInterval = 0.5

-- Animated in place, like the caret, so a spinning host doesn't redraw rows.
local spinInterval = 0.08
local spinFrames = {}
for _, glyph in ipairs({ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }) do
    table.insert(spinFrames, hs.styledtext.new(glyph, { font = { name = "Menlo", size = 14 }, color = { hex = blue } }))
end

-- AppKit's search template is the magnifyingglass SF Symbol. Tint it once
-- since canvas draws template images in black even on dark backgrounds.
local iconSize = 18
local searchIcon
do
    local icon = hs.canvas.new({ x = 0, y = 0, w = iconSize, h = iconSize })
    icon[1] = { type = "image", image = hs.image.imageFromName("NSTouchBarSearchTemplate"), imageAlpha = 1 }
    icon[2] = { type = "rectangle", action = "fill", fillColor = { hex = muted }, compositeRule = "sourceAtop" }
    searchIcon = icon:imageFromCanvas()
    icon:delete()
end

local function closePrompt(row)
    if row.kind == "session" then
        local tabs, panes = #row.tabs, 0
        if tabs == 0 then return ('Close empty session "%s"?'):format(row.label) end
        for _, tab in ipairs(row.tabs) do panes = panes + #tab.children end
        return ('Close session "%s"?  %d %s, %d %s'):format(row.label,
            tabs, tabs == 1 and "tab" or "tabs", panes, panes == 1 and "pane" or "panes")
    end
    local labels = {}
    for _, pane in ipairs(row.panes) do table.insert(labels, pane.label) end
    return ('Close tab "%s"?  %s'):format(row.label, table.concat(labels, ", "))
end

local function draw()
    local s = state
    local elements = {}
    local function rect(x, y, w, h, color, radius)
        table.insert(elements, { type = "rectangle", action = "fill", fillColor = { hex = color },
            frame = { x = x, y = y, w = w, h = h }, roundedRectRadii = { xRadius = radius, yRadius = radius } })
    end
    local function line(x, y, w, value, color, marks, overflow)
        local styled = hs.styledtext.new(value, { font = { name = "Menlo", size = 14 }, color = { hex = color },
            paragraphStyle = { lineBreak = overflow or "truncateTail" } })
        for i in pairs(marks or {}) do styled = styled:setStyle({ color = { hex = gold } }, i, i) end
        local element = { type = "text", text = styled, frame = { x = x, y = y, w = w, h = 21 } }
        table.insert(elements, element)
        return element
    end
    rect(0, 0, s.w, s.h, "#191b23", 12)
    local width = s.w - 2 * inputInset
    rect(inputInset, inputInset, width, inputHeight, "#7199ce", 7)
    rect(inputInset + 1, inputInset + 1, width - 2, inputHeight - 2, "#242b39", 6)
    local iconX = inputInset + 8
    table.insert(elements, { type = "image", image = searchIcon,
        frame = { x = iconX, y = inputInset + (inputHeight - iconSize) / 2, w = iconSize, h = iconSize } })
    local x, y = iconX + iconSize + 6, inputInset + inputPadding
    local textWidth = s.w - inputInset - x - 10
    local input = line(x, y, textWidth, s.query .. "▏", text, nil, "truncateHead")
    input.id = "input"
    s.withCaret = input.text:setStyle({ color = { hex = blue } }, -#"▏", -1)
    s.withoutCaret = input.text:setStyle({ color = { alpha = 0 } }, -#"▏", -1)
    input.text = s.caretVisible and s.withCaret or s.withoutCaret
    if s.query == "" then line(x + 4, y, textWidth - 4, "Search sessions, tabs, panes...", muted) end
    local numberWidth = s.showNumbers and (#tostring(#s.numbered) * 9 + 8) or 0
    local cursor = s.cursor or 1
    s.spinners = {}
    s.top = math.max(1, cursor - s.limit + 1, math.min(s.top, cursor, #s.rows - s.limit + 1))
    for i = s.top, math.min(#s.rows, s.top + s.limit - 1) do
        local row = s.rows[i]
        local y, x = resultsY + (i - s.top) * rowHeight, 18 + (row.depth - 1) * 22
        if i == s.cursor then rect(10, y - 4, s.w - 20, rowHeight, "#354665", 4) end
        if s.showNumbers and row.target then line(18, y, numberWidth, tostring(row.number), blue) end
        x = x + numberWidth
        if row.target then
            line(x, y, 18, row.branch and (row.open and "▾" or "▸") or "·", muted)
            local color = statusColors[row.status]
            if color then rect(s.w - 100, y + 5, 8, 8, color, 4) end
            line(s.w - 82, y, 70, row.kind, muted)
            x = x + 18
        end
        local stale = not row.target and servers.status(row.host)
        if stale == "loading" then
            local id = "spinner" .. i
            table.insert(s.spinners, id)
            table.insert(elements, { type = "text", id = id, text = spinFrames[s.frame],
                frame = { x = s.w - 104, y = y, w = 18, h = 21 } })
        end
        if stale then line(s.w - 82, y, 70, stale, muted) end
        line(x, y, s.w - x - 108, row.label, row.target and text or stale and muted or blue, row.marks)
    end
    if #s.rows == 0 then line(18, resultsY, s.w - 36, "No matches", muted) end
    local status = "↑↓: move   Tab: fold   ⇧Tab: all   Ctrl-U/D: ½ page"
    local selected = s.rows[s.cursor]
    local actions = "Enter: select   Esc: quit"
    if selected and (selected.kind == "session" or selected.kind == "tab") then
        actions = "Enter: select   Ctrl-X: close " .. selected.kind .. "   Esc: quit"
    end
    if s.confirm then
        status = closePrompt(selected)
        actions = "Enter/y: close   Esc/n: cancel"
    elseif s.showNumbers then
        status = "Cmd + number: highlight"
        if s.digits and not s.cursor then status = "No entry " .. s.digits end
        actions = "Release Cmd, then Enter: select"
    end
    line(18, s.h - 52, s.w - 36, status, s.confirm and gold or muted)
    line(18, s.h - 30, s.w - 36, actions, s.confirm and text or muted)
    s.canvas:replaceElements(elements):show()
end

local function update()
    -- Don't let a server refresh renumber targets mid-chord.
    if not state or state.digits then return end
    local s = state
    s.rows, s.cursor = tree(servers.hosts, s.query, s.expanded, s.current, s.preferred)
    -- A refresh must never transfer confirmation to another target or layout.
    if s.confirm then
        local row = s.rows[s.cursor]
        if not row or row.host ~= s.confirm.host or row.id ~= s.confirm.id
            or row.parent.id ~= s.confirm.parent.id or not row.host.live
            or row.revision ~= s.confirm.revision then
            s.confirm = nil
        end
    end
    s.numbered = {}
    for i, row in ipairs(s.rows) do
        if row.target then
            row.number = #s.numbered + 1
            s.numbered[row.number] = i
        end
    end
    draw()
end

local function close()
    if not state then return end
    state.blink:stop()
    state.spin:stop()
    state.keys:stop()
    state.canvas:delete()
    state = nil
end

local function move(step, page)
    local s = state
    if not s.cursor then return end
    local i = s.cursor
    if page then
        local distance = step * (s.limit // 2)
        i = math.max(1, math.min(#s.rows, i + distance))
        while not s.rows[i].target and s.rows[i + step] do i = i + step end
        while not s.rows[i].target do i = i - step end
        s.top = s.top + i - s.cursor
    else
        repeat i = (i - 1 + step) % #s.rows + 1 until s.rows[i].target
    end
    s.cursor, s.preferred = i, s.rows[i].id
    draw()
end

local function clearNumber(row)
    state.digits = nil
    if row then state.preferred = row.id end
    update()
end

local function adjacentTarget(s, kind)
    local previous
    for i, row in ipairs(s.rows) do
        if row.kind == kind then
            if i > s.cursor then return row.id end
            if i < s.cursor then previous = row.id end
        end
    end
    return previous
end

local function keypress(event)
    local s = state
    local row = s.rows[s.cursor]
    local flags = event:getFlags()
    if event:getType() == hs.eventtap.event.types.flagsChanged then
        if flags.cmd == s.showNumbers then return false end
        s.showNumbers = flags.cmd
        if not flags.cmd and s.digits then
            clearNumber(row)
        else
            draw()
        end
        return false
    end
    local key = hs.keycodes.map[event:getKeyCode()]
    local cmdOnly = flags.cmd and not (flags.ctrl or flags.alt or flags.shift)
    local enter = key == "return" or key == "padenter"
    if (enter or s.confirm) and event:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0 then
        return true
    end
    if s.confirm then
        if key == "escape" or key == "n" or (flags.ctrl and key == "c") then
            s.confirm = nil
            draw()
        elseif (enter or key == "y") and not (flags.cmd or flags.ctrl or flags.alt) then
            if servers.closeTarget(s.confirm) then s.preferred = adjacentTarget(s, s.confirm.kind) end
            s.confirm = nil
            update()
        end
    elseif key == "escape" or (flags.ctrl and key == "c") then
        close()
    elseif flags.ctrl and key == "x" and not (flags.cmd or flags.alt or flags.shift) then
        if row and (row.kind == "tab" or row.kind == "session") then
            if not row.host.live then
                hs.alert.show("Cannot close a " .. row.kind .. " while " .. row.host.label .. " is reconnecting")
            elseif row.kind == "session" and not row.revision then
                hs.alert.show("Session layout unavailable")
            else
                s.confirm, s.preferred = row, row.id
                draw()
            end
        end
    elseif cmdOnly and key == "delete" then
        if s.digits then clearNumber(row) end
    elseif cmdOnly and key and key:match("^%d$") then
        if event:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0 then return true end
        s.showNumbers = true
        s.digits = (s.digits or "") .. key
        s.cursor = s.numbered[tonumber(s.digits)]
        draw()
    elseif flags.cmd then
        close()
        return false
    elseif enter then
        close()
        if row then servers.select(row) end
    elseif key == "up" or key == "down" or (flags.ctrl and (key == "p" or key == "n")) then
        move((key == "up" or key == "p") and -1 or 1)
    elseif flags.ctrl and (key == "u" or key == "d") then
        move(key == "u" and -1 or 1, true)
    elseif key == "tab" and flags.shift then
        local expand = false
        for _, branch in ipairs(s.rows) do
            if branch.target and branch.branch and not branch.open then expand = true; break end
        end
        s.expanded = { all = expand }
        if row and not expand and row.kind == "pane" then row = row.parent end
        s.preferred = row and row.id
        update()
    elseif key == "tab" then
        if row and (row.branch or row.parent.target) then
            local branch = row.branch and row or row.parent
            s.expanded[branch.id], s.preferred = not branch.open, branch.id
            update()
        end
    elseif key == "left" or key == "right" then
        if row then
            local right = key == "right"
            if row.branch and right ~= row.open then
                s.expanded[row.id], s.preferred = right, row.id
            elseif right and row.open then
                s.preferred = s.rows[s.cursor + 1].id
            elseif not right and row.parent.target then
                s.preferred = row.parent.id
            end
            update()
        end
    else
        if key == "delete" then
            s.query = s.query:sub(1, (utf8.offset(s.query, -1) or 1) - 1)
        else
            local str = event:getCharacters()
            if flags.ctrl or not str or str:find("%c") then return true end
            s.query = s.query .. str
        end
        s.caretVisible = true
        s.blink:setNextTrigger(blinkInterval)
        s.expanded, s.preferred = {}, nil
        update()
    end
    return true
end

local function open(_, params)
    local app = hs.application.frontmostApplication()
    if app:bundleID() ~= appID then return end
    close()
    servers.start(update)
    local window = app:focusedWindow()
    if not window then return end
    local frame = window:frame()
    local fixedHeight = resultsY + 64 -- two footer lines
    local limit = math.max(3, math.min(18, (frame.h - fixedHeight - 32) // rowHeight))
    local w, h = math.min(700, frame.w - 30), fixedHeight + limit * rowHeight
    local canvas = hs.canvas.new({ x = frame.x + (frame.w - w) / 2, y = frame.y + (frame.h - h) / 2, w = w, h = h })
    canvas:level(hs.canvas.windowLevels.floating):behaviorAsLabels({ "canJoinAllSpaces", "transient" })
    local types = hs.eventtap.event.types
    state = { canvas = canvas, w = w, h = h, limit = limit, top = 1, current = params.block,
        showNumbers = hs.eventtap.checkKeyboardModifiers().cmd, query = "", expanded = {},
        keys = hs.eventtap.new({ types.keyDown, types.flagsChanged }, keypress) }
    state.caretVisible = true
    state.frame, state.spinners = 1, {}
    state.spin = hs.timer.doEvery(spinInterval, function()
        if #state.spinners == 0 then return end
        state.frame = state.frame % #spinFrames + 1
        for _, id in ipairs(state.spinners) do canvas[id].text = spinFrames[state.frame] end
    end)
    state.blink = hs.timer.doEvery(blinkInterval, function()
        state.caretVisible = not state.caretVisible
        canvas.input.text = state.caretVisible and state.withCaret or state.withoutCaret
    end)
    update()
    state.keys:start()
    if not state.keys:isEnabled() then close(); hs.alert.show("Cannot intercept keys for Rex picker") end
end

function Picker.start()
    hs.urlevent.bind("rex-picker", open)
    local apps = hs.application.watcher
    watcher = apps.new(function(_, event, app)
        if not app or app:bundleID() ~= appID then return end
        if event == apps.deactivated then close() end
        if event == apps.terminated then servers.stop() end
        if event == apps.launched then servers.start(update) end
    end):start()
    if hs.application.get(appID) then servers.start(update) end
end

function Picker.stop()
    close()
    watcher:stop()
    hs.urlevent.bind("rex-picker", nil)
    servers.stop()
end

return Picker
