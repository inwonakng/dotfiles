local osascript = require("hs.osascript")
local AX = require("nav.ax")

-- Return only viewport-relative rectangles, in fractions so page zoom is accounted for.
local scan = [=[
with timeout of 1 second
    tell application "Safari" to do JavaScript "(() => {
        const frames = [];
        const {width, height, offsetLeft, offsetTop} = visualViewport;
        for (const el of document.querySelectorAll('body *')) {
            const r = el.getBoundingClientRect();
            const x = Math.max(offsetLeft, r.left), y = Math.max(offsetTop, r.top);
            const w = Math.min(offsetLeft + width, r.right) - x, h = Math.min(offsetTop + height, r.bottom) - y;
            if (w <= 0 || h <= 0 || getComputedStyle(el).cursor !== 'pointer') continue;
            // Cursor is inherited. Skip labels and icons inside the same control.
            if (getComputedStyle(el.parentElement).cursor === 'pointer') continue;
            if (el.closest(':disabled, [aria-disabled=true]')) continue;
            const hit = document.elementFromPoint(x + w / 2, y + h / 2);
            if (!el.contains(hit) || getComputedStyle(hit).cursor !== 'pointer') continue;
            frames.push([(x - offsetLeft) / width, (y - offsetTop) / height, w / width, h / height]);
            if (frames.length >= %d) break;
        }
        return frames;
    })()" in current tab of window id %d
end timeout
]=]

-- AX rounds bounds to screen points. Reuse a hint if its click already lands here.
local function covered(targets, frame)
    for _, target in ipairs(targets) do
        local f = target.frame
        local x, y = f.x + f.w / 2, f.y + f.h / 2
        if x >= frame.x and x < frame.x + frame.w and y >= frame.y and y < frame.y + frame.h then
            return true
        end
    end
    return false
end

-- Page scripts can affect the result. Never let them place a hint outside the web area.
local function valid(rect)
    if type(rect) ~= "table" then return false end
    for i = 1, 4 do
        if type(rect[i]) ~= "number" or not (rect[i] >= 0 and rect[i] <= 1) then return false end
    end
    return rect[1] + rect[3] <= 1 and rect[2] + rect[4] <= 1
end

local function supplement(context, viewport, targets, limit, checkpoint)
    checkpoint()
    local ok, frames = osascript.applescript(scan:format(limit, context.window:id()))
    if not ok or type(frames) ~= "table" or #frames > limit then return end
    for _, rect in ipairs(frames) do
        checkpoint()
        if not valid(rect) then return end
        local frame = { x = viewport.x + rect[1] * viewport.w, y = viewport.y + rect[2] * viewport.h,
            w = rect[3] * viewport.w, h = rect[4] * viewport.h }
        local visible, display = AX.visible(frame, context.displays)
        if visible and not covered(targets, visible) then
            targets[#targets + 1] = { frame = visible, display = display }
            if #targets >= limit then break end
        end
    end
end

return supplement
