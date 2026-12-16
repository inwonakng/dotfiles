const { contains } = require('./nav')

// Apple Events are optional. Only accept bounded, viewport-relative rectangles.
async function scan(windowId, limit) {
  const script = `with timeout of 1 second
    tell application "Safari" to do JavaScript "(() => {
        const frames = [];
        const {width, height, offsetLeft, offsetTop} = visualViewport;
        for (const el of document.querySelectorAll('body *')) {
            const r = el.getBoundingClientRect();
            const l = Math.max(offsetLeft, r.left), t = Math.max(offsetTop, r.top);
            const right = Math.min(offsetLeft + width, r.right), bottom = Math.min(offsetTop + height, r.bottom);
            if (right <= l || bottom <= t || getComputedStyle(el).cursor !== 'pointer') continue;
            // Cursor is inherited. Skip icons and labels inside the same control.
            if (getComputedStyle(el.parentElement).cursor === 'pointer') continue;
            if (el.closest(':disabled, [aria-disabled=true]')) continue;
            const hit = document.elementFromPoint((l + right) / 2, (t + bottom) / 2);
            if (!el.contains(hit) || getComputedStyle(hit).cursor !== 'pointer') continue;
            frames.push([(l - offsetLeft) / width, (t - offsetTop) / height,
                (right - offsetLeft) / width, (bottom - offsetTop) / height]
                .map(n => Math.round(n * 100000)).join(','));
            if (frames.length >= ${limit}) break;
        }
        return frames.join(';');
    })()" in current tab of window id ${windowId}
end timeout`
  try {
    const { stdout } = await hs.task.runAsync('/usr/bin/osascript', ['-e', script], { timeout: 0.4 })
    if (stdout.length <= limit * 28) return stdout.trim().split(';')
  } catch { /* Fall back to Accessibility when Safari denies scripting. */ }
  return []
}

function append(s, targets, rows, viewport, limit) {
  for (const row of rows) {
    if (targets.length >= limit || row.length > 27 || !/^\d+,\d+,\d+,\d+$/.test(row)) return
    const [x, y, r, b] = row.split(',').map(Number)
    if (x >= r || y >= b || r > 100000 || b > 100000) continue
    const visible = s.visible({ x: viewport.x + x * viewport.w / 100000, y: viewport.y + y * viewport.h / 100000,
      w: (r - x) * viewport.w / 100000, h: (b - y) * viewport.h / 100000 })
    if (visible && !targets.some(({ frame: f }) => contains(visible.frame, { x: f.x + f.w / 2, y: f.y + f.h / 2 }))) {
      targets.push(visible)
    }
  }
}
module.exports = { scan, append }
