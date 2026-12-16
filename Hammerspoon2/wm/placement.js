const { layout } = require('./config')

const rect = f => new HSRect(f.x, f.y, f.w, f.h)
const equal = (a, b) => a && b && a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h
const clamp = (n, start, length, size) => Math.max(start, Math.min(n, start + length - size))

function floatFrame(item, area) {
  if (item.zoom) return area
  if (item.summoned) {
    const w = Math.min(area.w, item.popupSize?.w ?? Math.floor(area.w * layout.popup.width))
    const h = Math.min(area.h, item.popupSize?.h ?? Math.floor(area.h * layout.popup.height))
    return { x: area.x + Math.floor((area.w - w) / 2), y: area.y + Math.floor((area.h - h) / 2), w, h }
  }
  const f = item.floatFrame ||= item.original, source = item.floatArea ||= area
  const sx = area.w / source.w, sy = area.h / source.h
  const w = Math.min(area.w, Math.round(f.w * sx)), h = Math.min(area.h, Math.round(f.h * sy))
  const target = { x: clamp(area.x + Math.round((f.x - source.x) * sx), area.x, area.w, w),
    y: clamp(area.y + Math.round((f.y - source.y) * sy), area.y, area.h, h), w, h }
  // A window first observed while parked has no usable saved position yet.
  if (f.x >= source.x + source.w - 1) {
    item.floatFrame = target
    item.floatArea = area
  }
  return target
}

function matches(item, target, f) {
  if (!f) return false
  if (!target.w) return f.x === target.x
  if (!item.popupSize || item.zoom) return equal(target, f)
  return f.w >= target.w && f.h >= target.h && Math.abs(2 * (f.x - target.x) + f.w - target.w) <= 2 &&
    Math.abs(2 * (f.y - target.y) + f.h - target.h) <= 2
}

function write(item, target, moveOnly, retry = false) {
  const win = item.window, { x, y, w, h } = target
  if (!w || moveOnly || (retry && !item.summoned)) {
    win.position = new HSPoint(x, y)
    if (w && !moveOnly) win.size = new HSSize(w, h)
  } else {
    win.moveAndResize(rect(target), 0)
    if (item.popupSize && !item.zoom) {
      const size = win.size
      if (size && (size.w !== w || size.h !== h)) win.position = new HSPoint(x + (w - size.w) / 2, y + (h - size.h) / 2)
    }
  }
}

function invalidate(item) {
  item.placement?.check?.stop()
  item.placement = item.scrollFit = undefined
}

// A move notification must not restart the retry budget. Some apps constrain
// their sizes; center the settled size and keep previews against the visible edge.
function verify(item, request = item.placement, late = false) {
  request.check?.stop()
  request.check = hs.timer.doAfter(late ? 0.45 : 0.1, () => {
    if (item.placement !== request) return
    request.check = undefined
    const { target, area } = request, actual = item.window.frame
    if (matches(item, request.fitted || target, actual)) {
      // A settled float can drift again later without a new layout request.
      if (area && item.floating && !item.summoned) request.corrected = false
      if (!late && item.summoned && area) verify(item, request, true)
      return
    }
    if (actual && !request.corrected) {
      request.corrected = true
      write(item, target, false, true)
      verify(item, request, true)
      return
    }
    if (actual && area && !item.floating && !request.fitted) {
      const dx = target.w - actual.w, dy = target.h - actual.h
      if (dx >= 0 && dy >= 0 && (dx || dy)) {
        let x = target.x + Math.floor(dx / 2)
        if (target.x < area.x) x = target.x + dx
        else if (target.x + target.w > area.x + area.w) x = target.x
        request.fitted = { x, y: target.y + Math.floor(dy / 2), w: actual.w, h: actual.h }
        if (dx && !item.zoom && !item.scrollFit && item.workspace.mode === 'scrolling') {
          item.scrollFit = { target, size: request.fitted }
          request.reflow()
          if (item.placement !== request) return
        }
        if (!equal(request.fitted, actual)) write(item, request.fitted, true)
        return
      }
    }
    request.failed = true
    console.warn(`Frame for ${item.id} did not settle`)
  })
}

function moved(item) {
  const request = item.placement
  if (!request || request.check) return
  const frame = item.window.frame?.toJSON()
  if (!frame || matches(item, request.fitted || request.target, frame)) return
  // A delayed parking move is not a user drag. macOS may adjust its y.
  if (item.floating && !item.summoned && !item.zoom && request.area && frame.x !== request.parkingX) {
    item.floatFrame = request.target = frame
    item.floatArea = request.area
    request.corrected = request.failed = false
    return true
  }
  if (!request.failed) verify(item)
}

// A preview crossing a shared display edge has to fold behind the anchor.
// Raise only misplaced layers to avoid stealing focus from a Rex float.
function stack(d, visible, raised) {
  const space = d.space, front = space.latest(), anchor = space.latest(false)
  if (!anchor || !(d.folded || front.floating)) { d.refused = undefined; return }
  const center = space.columns.indexOf(anchor.column), rank = new Map()
  space.columns.forEach((column, i) => {
    for (const item of column) if (visible.has(item)) rank.set(item.id, d.folded ? Math.abs(i - center) : 0)
  })
  if (front.floating) rank.set(front.id, -1)
  const order = hs.window.orderedWindows().map(w => w.id).filter(id => rank.has(id))
  let deepest = -1, repair = -2
  const buried = new Set()
  for (const id of order) {
    const depth = rank.get(id)
    if (depth < deepest) {
      buried.add(id)
      repair = Math.max(repair, depth)
    }
    deepest = Math.max(depth, deepest)
  }
  if (!buried.size) { d.refused = undefined; return }
  const plan = space.recent.filter(i => i !== front && (rank.get(i.id) < repair || buried.has(i.id)))
  plan.sort((a, b) => rank.get(b.id) - rank.get(a.id))
  plan.push(front)
  const signature = plan.map(i => i.id).join(',')
  if (d.refused === signature) return
  d.refused = signature
  for (const item of plan) {
    item.window.raise()
    raised.add(item)
  }
}

function apply(desktop, windows, reflow) {
  const visible = new Map(), batch = [], outgoing = [], raised = new Set()
  const right = desktop.displays.map(d => d.full).reduce((a, b) => a.x + a.w >= b.x + b.w ? a : b)
  const corner = { x: right.x + right.w - 1, y: right.y + right.h - 1 }
  function prepare(list, item, target, area) {
    if (equal(item.placement?.target, target)) {
      item.placement.area = area
      return
    }
    const actual = item.window.frame
    list.push({ item, target, area, reflow, parkingX: corner.x, write: !matches(item, target, actual),
      moveOnly: actual && actual.w === target.w && actual.h === target.h })
  }
  const active = desktop.active
  for (const d of [active, ...desktop.displays.filter(d => d !== active)]) {
    const { space, full, area } = d
    if (!space) {
      for (const item of windows.values()) {
        if (item.inactive || item.display !== d.id) continue
        visible.set(item, floatFrame(item, area))
        prepare(batch, item, visible.get(item), area)
      }
      continue
    }
    d.folded = false
    for (const [item, f] of space.frames(area)) {
      if (desktop.displays.some(({ full: a }) => a !== full && f.x < a.x + a.w && f.x + f.w > a.x &&
        f.y < a.y + a.h && f.y + f.h > a.y)) {
        f.x = clamp(f.x, area.x, area.w, f.w)
        d.folded = true
      }
      visible.set(item, f)
    }
    for (const item of space.recent) {
      if (item.floating && !item.inactive) visible.set(item, floatFrame(item, area))
      if (visible.has(item)) prepare(batch, item, visible.get(item), area)
    }
  }
  // Leave one pixel on the outermost display. Never minimize or hide an app.
  for (const item of windows.values()) if (!item.inactive && !visible.has(item)) prepare(outgoing, item, corner, null)
  if (outgoing.length > 1) {
    const order = new Map(hs.window.orderedWindows().map((w, i) => [w.id, i]))
    outgoing.sort((a, b) => (order.get(b.item.id) ?? Infinity) - (order.get(a.item.id) ?? Infinity))
  }
  batch.push(...outgoing)
  for (const change of batch) {
    const { item, target, moveOnly } = change
    item.placement?.check?.stop()
    item.placement = change
    if (change.write) {
      item.placed = true
      write(item, target, moveOnly)
    }
  }
  for (const c of batch) if (c.write || (c.item.summoned && c.area)) verify(c.item)
  for (const d of desktop.displays) if (d.space) stack(d, visible, raised)
  return raised
}

function release(item) {
  invalidate(item)
  if (!item.placed || item.window.isFullscreen) return
  const screen = hs.screen.all().find(s => s.uuid === item.originalScreen) || hs.screen.main()
  if (screen) item.window.moveAndResize(rect(item.original).fit(screen.frame), 0)
}

module.exports = { apply, moved, invalidate, release, verify }
