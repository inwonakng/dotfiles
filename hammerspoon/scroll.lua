local eventtap = require("hs.eventtap")
local hotkey = require("hs.hotkey")
local mouse = require("hs.mouse")
local timer = require("hs.timer")
local AX = require("nav.ax")
local Overlay = require("nav.overlay")
local Session = require("nav.session")

local M = {}
local session, toggleKey
local keys = "asfqwertyipzxcvbnm" -- Do not shadow scrolling commands.
local directions = { h = { 1, 0 }, l = { -1, 0 }, j = { 0, -1 }, k = { 0, 1 } }
local blue = { red = 0.16, green = 0.55, blue = 1, alpha = 1 }
local white = { white = 1, alpha = 1 }
local interval = 1 / 120
local speed = 1120
local faster = 2.25
local accelTime = 0.018
local brakeTime = 0.014
local stopSpeed = 7
local pageTime = 0.30
local fastPageTime = 0.17
local turn = 2 * math.pi

local function contains(frame, point)
    return point.x >= frame.x and point.x < frame.x + frame.w
        and point.y >= frame.y and point.y < frame.y + frame.h
end

function M.scan(context, checkpoint)
    local areas, web = {}, {}
    AX.walk(context, function(element, role, frame, display, _, hasFrame)
        if not hasFrame or frame.w < 4 or frame.h < 4 then return end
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
    state.pages = {}
end

local function approach(current, goal, dt)
    local tau = goal == 0 and brakeTime or accelTime
    local blend = 1 - math.exp(-dt / tau)
    local next = current + (goal - current) * blend
    local distance = goal * dt + (current - goal) * tau * blend
    if goal == 0 and math.abs(next) < stopSpeed then next = 0 end
    return next, distance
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
    -- Each key adds a glide with zero velocity at both ends, without restarting the others.
    for i = #state.pages, 1, -1 do
        local page = state.pages[i]
        local t = math.min(1, (now - page.started) / page.duration)
        local delivered = t == 1 and page.distance or page.distance * (t - math.sin(turn * t) / turn)
        dy, page.delivered = dy + delivered - page.delivered, delivered
        if t == 1 then table.remove(state.pages, i) end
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

local function holdDirection(state, key, repeated, now)
    state.lastG = nil
    -- A disabled/re-enabled tap can miss keyUp. Renew motion only on fresh repeats.
    state.held[key] = now + state.repeatGrace + (repeated and 0 or state.repeatDelay)
    animate(state)
end

local function releaseDirection(state, key)
    state.held[key] = nil
end

local function pageDuration(duration, repeatInterval)
    -- When each glide spans whole repeat periods, overlapping cosine velocities sum to a steady speed.
    local periods = repeatInterval > 0 and math.floor(duration / repeatInterval + 0.5) or 0
    return periods >= 2 and periods * repeatInterval or duration
end

local function pageBy(state, key, shift, now)
    state.lastG = nil
    local distance = state.areas[state.selected].frame.h * (key == "d" and -0.5 or 0.5)
    state.pages[#state.pages + 1] = { distance = distance, delivered = 0, started = now,
        duration = shift and state.fastPageDuration or state.pageDuration }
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

local function keyDown(state, key, event, flags)
    if not state.areas or flags.cmd or flags.ctrl or flags.alt or flags.fn then return false end
    if key == "tab" then
        state:defer(cycleArea, flags.shift)
    elseif key == "d" or key == "u" then
        state:defer(pageBy, key, flags.shift, timer.absoluteTime() / 1e9)
    elseif key == "g" or directions[key] then
        local repeated = event:getProperty(eventtap.event.properties.keyboardEventAutorepeat) ~= 0
        local now = timer.absoluteTime() / 1e9
        if directions[key] then state:defer(holdDirection, key, repeated, now)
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
        if directions[key] then state:defer(releaseDirection, key) end
    end, function(state, context)
        if not context.window then state:close(); return end
        -- Allow for the system's initial repeat delay, but bound motion if repeat is disabled.
        state.repeatDelay = math.min(2, math.max(0, eventtap.keyRepeatDelay()))
        local repeatInterval = eventtap.keyRepeatInterval()
        state.repeatGrace = math.min(1, math.max(0.25, 3 * repeatInterval))
        state.pageDuration = pageDuration(pageTime, repeatInterval)
        state.fastPageDuration = pageDuration(fastPageTime, repeatInterval)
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
    if session then session:close(); session = nil end
    if toggleKey then toggleKey:delete(); toggleKey = nil end
end

return M
