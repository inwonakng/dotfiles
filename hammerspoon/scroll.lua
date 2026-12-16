--[[
Click mode (Cmd+Ctrl+Space, hints.lua) setup:
  * In System Settings > Privacy & Security > Accessibility, enable Hammerspoon.
    If macOS uses this shortcut for Emoji & Symbols, change that shortcut first.
  * For Safari controls missing from Accessibility, enable Safari > Settings > Advanced >
    Show features for web developers, then Developer > Allow JavaScript from Apple Events.
    Approve Hammerspoon controlling Safari when prompted (Privacy & Security > Automation).
    This lets apps authorized to control Safari run scripts on open pages.
  * Reload Hammerspoon with Ctrl+Option+Shift+R after installing the config.
Without Safari automation, click mode still labels standard Accessibility controls.
]]
local eventtap = require("hs.eventtap")
local hotkey = require("hs.hotkey")
local mouse = require("hs.mouse")
local timer = require("hs.timer")
local AX = require("nav.ax")
local Overlay = require("nav.overlay")
local Session = require("nav.session")

local M = {}
local session, toggleKey, releaseTap
local keys = "asfowertyipzxcvbnm" -- Do not shadow scrolling commands.
local directions = { h = { 1, 0 }, l = { -1, 0 }, j = { 0, -1 }, k = { 0, 1 } }
local blue = { red = 0.16, green = 0.55, blue = 1, alpha = 1 }
local white = { white = 1, alpha = 1 }
local interval = 1 / 120
local speed = 1120
local faster = 2.25
local accelTime = 0.018
local brakeTime = 0.014
local stopSpeed = 7
local pageHoldTime = 0.15
local pageTailTime = 0.09

local function contains(frame, point)
    return point.x >= frame.x and point.x < frame.x + frame.w
        and point.y >= frame.y and point.y < frame.y + frame.h
end

local function sameBounds(a, b)
    return a and b and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

-- Safari can wrap a web view in another scroll area with the same bounds.
local function mergeNestedArea(areas, element, frame, checkpoint)
    for _, area in ipairs(areas) do
        -- Clipping can make different-sized areas look identical on screen.
        if sameBounds(area.frame, frame) and sameBounds(AX.frame(area.element), AX.frame(element)) then
            local parent = element:attributeValue("AXParent")
            while parent do
                checkpoint()
                if parent == area.element then
                    if element:attributeValue("AXVerticalScrollBar") and not parent:attributeValue("AXVerticalScrollBar") then
                        area.element = element
                    end
                    return true
                end
                parent = parent:attributeValue("AXParent")
            end
        end
    end
    return false
end

function M.scan(context, checkpoint)
    local areas, web = {}, {}
    AX.walk(context, function(element, role, frame, display, _, hasFrame)
        if not hasFrame or frame.w < 4 or frame.h < 4 then return end
        if role == "AXScrollArea" and mergeNestedArea(areas, element, frame, checkpoint) then return end
        local list = role == "AXScrollArea" and areas or role == "AXWebArea" and web
        if list then list[#list + 1] = { element = element, frame = frame, display = display, size = frame.w * frame.h } end
    end, checkpoint)
    -- Electron can expose the viewport as AXWebArea without any AXScrollArea.
    for _, viewport in ipairs(web) do
        local covered = false
        for _, area in ipairs(areas) do
            local overlap = AX.intersection(area.frame, viewport.frame)
            if overlap and overlap.w * overlap.h == viewport.size then covered = true; break end
        end
        if not covered then areas[#areas + 1] = viewport end
    end
    -- Keep the first (outermost) area on ties so selection is predictable.
    local largest = 1
    for i, area in ipairs(areas) do
        if area.size > areas[largest].size then largest = i end
        if #areas > 1 then
            area.label = keys:sub(i, i):match(".")
            area.outline = true
        end
    end
    return { areas = areas, largest = largest }
end

local function emit(state, x, y)
    if x == 0 and y == 0 then return end
    -- Leave the pointer alone, and don't scroll another area if the user moves it away.
    if contains(state.areas[state.selected].frame, mouse.absolutePosition()) then
        eventtap.event.newScrollEvent({ x, y }, {}, "pixel"):post()
    end
end

local function halt(state)
    if state.motionTimer then state.motionTimer:stop(); state.motionTimer = nil end
    state.vx, state.vy, state.rx, state.ry = 0, 0, 0, 0
    state.pages, state.heldPages = {}, {}
end

local function approach(current, goal, dt)
    local tau = goal == 0 and brakeTime or accelTime
    local blend = 1 - math.exp(-dt / tau)
    local next = current + (goal - current) * blend
    local distance = goal * dt + (current - goal) * tau * blend
    if goal == 0 and math.abs(next) < stopSpeed then next = 0 end
    return next, distance
end

local function rampIntegral(t)
    -- A smooth rise to full speed with enough distance left for the tap tail.
    return t ^ 5 * (3 - 2 * t) / 3
end

local function stepPage(state, page, now, dt)
    local held = state.heldPages[page.key] == page
    if held and now >= page.expires then
        state.heldPages[page.key], held = nil, false
    end
    if page.velocity then
        local distance
        page.velocity, distance = approach(page.velocity, held and page.speed or 0, dt)
        return distance, page.velocity == 0
    end

    local delivered
    if now <= page.holdAt then
        delivered = page.speed * pageHoldTime * rampIntegral((now - page.started) / pageHoldTime)
    elseif held then
        -- Keep the ramp's peak as the hold speed, even on a late tick.
        page.velocity = page.speed
        delivered = page.speed * (pageHoldTime / 3 + (now - page.holdAt))
    else
        local remaining = page.holdAt + pageTailTime - now
        if remaining <= 0 then return page.distance - page.delivered, true end
        delivered = page.distance - page.speed * pageTailTime * rampIntegral(remaining / pageTailTime)
    end
    local distance = delivered - page.delivered
    page.delivered = delivered
    return distance, false
end

local function round(value)
    return value >= 0 and math.floor(value + 0.5) or math.ceil(value - 0.5)
end

local function tick(state)
    local now = timer.absoluteTime() / 1e9
    local dt = now - state.lastTime
    state.lastTime = now
    local gx, gy = 0, 0
    for key, untilTime in pairs(state.held) do
        if now < untilTime then
            local direction = directions[key]
            gx, gy = gx + direction[1], gy + direction[2]
        else
            state.held[key] = nil
        end
    end
    local factor = speed
    if gx ~= 0 or gy ~= 0 then
        if eventtap.checkKeyboardModifiers().shift then factor = factor * faster end
        if gx ~= 0 and gy ~= 0 then factor = factor / math.sqrt(2) end
    end
    local dx, dy
    state.vx, dx = approach(state.vx, gx * factor, dt)
    state.vy, dy = approach(state.vy, gy * factor, dt)
    for i = #state.pages, 1, -1 do
        local distance, finished = stepPage(state, state.pages[i], now, dt)
        dy = dy + distance
        if finished then table.remove(state.pages, i) end
    end
    -- Keep fractional pixels so low velocities and timer jitter aren't quantized away.
    local x, y = round(dx + state.rx), round(dy + state.ry)
    state.rx, state.ry = dx + state.rx - x, dy + state.ry - y
    emit(state, x, y)
    if #state.pages == 0 and gx == 0 and gy == 0 and state.vx == 0 and state.vy == 0 then halt(state) end
end

local function animate(state)
    if state.motionTimer then return end
    state.lastTime = timer.absoluteTime() / 1e9
    state.motionTimer = timer.doEvery(interval, function() state:guard(tick, state) end)
end

local function selectArea(state, index)
    halt(state)
    state.held, state.lastG, state.selected = {}, nil, index
    local frame = state.areas[index].frame
    if not contains(frame, mouse.absolutePosition()) then
        mouse.absolutePosition({ x = frame.x + frame.w / 2, y = frame.y + frame.h / 2 })
    end
    state.overlay:draw(state.areas, index)
end

local function jump(state, bottom)
    halt(state)
    state.held = {}
    local area = state.areas[state.selected].element
    local bar = area:attributeValue("AXVerticalScrollBar")
    if bar then
        local edge = bar:attributeValue(bottom and "AXMaxValue" or "AXMinValue") or (bottom and 1 or 0)
        if bar:setAttributeValue("AXValue", edge) then return end
    end
    emit(state, 0, bottom and -1000000 or 1000000)
end

local function repeatExpiry(state, repeated, now)
    -- A disabled/re-enabled tap can miss keyUp. Renew motion only on fresh repeats.
    return now + state.repeatGrace + (repeated and 0 or state.repeatDelay)
end

local function holdDirection(state, key, repeated, now)
    state.lastG = nil
    state.held[key] = repeatExpiry(state, repeated, now)
    animate(state)
end

local function releaseKey(state, key)
    if directions[key] then state.held[key] = nil
    else state.heldPages[key] = nil end
end

local function holdPage(state, key, repeated, now)
    state.lastG = nil
    local expires = repeatExpiry(state, repeated, now)
    if repeated then
        local page = state.heldPages[key]
        if page then page.expires = expires end
        return
    end

    local distance = state.areas[state.selected].frame.h * (key == "d" and -0.5 or 0.5)
    local page = {
        key = key, started = now, expires = expires, distance = distance, delivered = 0,
        holdAt = now + pageHoldTime,
        -- Each ramp averages one third of the peak speed, keeping the tap exactly half a page.
        speed = distance / ((pageHoldTime + pageTailTime) / 3),
    }
    state.heldPages[key] = page
    state.pages[#state.pages + 1] = page
    animate(state)
end

local function jumpChord(state, shift, now)
    if shift or (state.lastG and now - state.lastG < 0.75) then
        state.lastG = nil
        jump(state, shift)
    else
        state.lastG = now
    end
end

local function cycleArea(state, shift)
    selectArea(state, (state.selected - 1 + (shift and -1 or 1)) % #state.areas + 1)
end

local function stopReleaseTap()
    if releaseTap then releaseTap:stop(); releaseTap = nil end
end

-- The session tap closes on exit, but a held q can keep repeating into the focused app.
local function swallowUntilRelease(code)
    stopReleaseTap()
    local types = eventtap.event.types
    releaseTap = eventtap.new({ types.keyDown, types.keyUp }, function(event)
        if event:getKeyCode() ~= code then return false end
        local released = event:getType() == types.keyUp
        if not released and event:getProperty(eventtap.event.properties.keyboardEventAutorepeat) ~= 0 then return true end
        stopReleaseTap()
        return released -- Pass a fresh press through if we missed keyUp.
    end):start()
end

local function keyDown(state, key, event, flags)
    if flags.cmd or flags.ctrl or flags.alt or flags.fn then return false end
    if key == "q" and not flags.shift then
        swallowUntilRelease(event:getKeyCode())
        state:cancel()
        return true
    end
    if not state.areas then return false end
    if key == "tab" then
        state:defer(cycleArea, flags.shift)
    elseif key == "d" or key == "u" or key == "g" or directions[key] then
        local repeated = event:getProperty(eventtap.event.properties.keyboardEventAutorepeat) ~= 0
        local now = timer.absoluteTime() / 1e9
        if directions[key] then state:defer(holdDirection, key, repeated, now)
        elseif key ~= "g" then state:defer(holdPage, key, repeated, now)
        elseif not repeated then state:defer(jumpChord, flags.shift, now) end
    else
        local index = state.labels[event:getCharacters(true)]
        if not index then return false end
        state:defer(selectArea, index)
    end
    return true
end

local function activate()
    if session and session:isActive() then session:close(); return end
    session = Session.open(keyDown, function(state, key)
        if directions[key] or key == "d" or key == "u" then state:defer(releaseKey, key) end
    end, function(state, context)
        if not context.window then state:close(); return end
        -- Allow for the system's initial repeat delay, but bound motion if repeat is disabled.
        state.repeatDelay = math.min(2, math.max(0, eventtap.keyRepeatDelay()))
        local repeatInterval = eventtap.keyRepeatInterval()
        state.repeatGrace = math.min(1, math.max(0.25, 3 * repeatInterval))
        state.onClose = halt
        state.overlay = Overlay.new(context.displays, blue, white)
        state:run(function(checkpoint)
            AX.enableWebAccessibility(context.app, context.appAX)
            return M.scan(context, checkpoint)
        end, function(result)
            if #result.areas == 0 then state:close(); return end
            state.areas, state.labels = result.areas, {}
            for i, area in ipairs(state.areas) do
                if area.label then state.labels[area.label] = i end
            end
            selectArea(state, result.largest)
        end)
    end)
end

function M.start()
    if toggleKey then return end
    toggleKey = hotkey.bind({ "ctrl", "alt" }, "space", activate)
end

function M.stop()
    stopReleaseTap()
    if session then session:close(); session = nil end
    if toggleKey then toggleKey:delete(); toggleKey = nil end
end

return M
