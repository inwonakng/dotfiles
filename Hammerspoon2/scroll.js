const nav = require('./nav')
const { watch, unwatch } = require('./input')
const labels = 'asfowertyipzxcvbnm'
const directions = { h: [-1, 0], l: [1, 0], j: [0, 1], k: [0, -1] }
const now = () => hs.timer.absoluteTime() / 1e9
// A tap of h/j/k/l moves exactly tapStep px; holding past holdAfter s starts continuous scrolling.
const tapStep = 30, tapTime = 0.1, holdAfter = 0.15
const same = (a, b) => a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h
let releaseTap

async function scan(s) {
  const areas = [], web = []
  await s.walk((element, role, visible, clip, bounds) => {
    const f = visible.frame
    if (!bounds || f.w < 4 || f.h < 4) return
    const item = { ...visible, element, bounds, size: f.w * f.h }
    if (role === 'AXWebArea') web.push(item)
    if (role !== 'AXScrollArea') return
    const outer = areas.find(a => same(a.frame, f) && same(a.bounds, bounds))
    if (outer) {
      if (element.attributeValue('AXVerticalScrollBar') && !outer.element.attributeValue('AXVerticalScrollBar')) outer.element = element
    } else areas.push(item)
  })
  for (const item of web) {
    if (!areas.some(a => {
      const part = nav.intersection(a.frame, item.frame)
      return part && part.w * part.h === item.size
    })) areas.push(item)
  }
  if (areas.length > 1) areas.forEach((a, i) => { a.label = labels[i]; a.outline = true })
  return areas
}

function approach(value, goal, dt) {
  const tau = goal ? 0.018 : 0.014, blend = 1 - Math.exp(-dt / tau)
  const next = value + (goal - value) * blend
  return [!goal && Math.abs(next) < 7 ? 0 : next, goal * dt + (value - goal) * tau * blend]
}

const ramp = t => t ** 5 * (3 - 2 * t) / 3
function stepPage(page, time, dt) {
  const held = time < page.expires, age = time - page.started
  if (page.velocity) {
    const [velocity, delta] = approach(page.velocity, held ? page.speed : 0, dt)
    page.velocity = velocity
    page.done = velocity === 0
    return delta
  }
  let delivered
  if (age <= 0.15) delivered = page.speed * 0.15 * ramp(age / 0.15)
  else if (held) {
    page.velocity = page.speed
    delivered = page.speed * (0.05 + age - 0.15)
  } else if (age >= 0.24) {
    delivered = page.distance
    page.done = true
  } else delivered = page.distance - page.speed * 0.09 * ramp((0.24 - age) / 0.09)
  const delta = delivered - page.delivered
  page.delivered = delivered
  return delta
}

async function setup(s) {
  if (!s.win) return s.close()
  const tap = hs.eventtap, held = new Map()
  const delay = Math.min(2, Math.max(0, tap.keyRepeatDelay()))
  const grace = Math.min(1, Math.max(0.25, 3 * tap.keyRepeatInterval()))
  let areas, selected, timer, lastTime, lastG, pages, steps, vx, vy, rx, ry
  function halt() {
    timer?.stop()
    timer = lastG = undefined
    held.clear()
    pages = []
    steps = []
    vx = vy = rx = ry = 0
  }
  s.onClose = halt
  function select(index) {
    halt()
    selected = index
    const f = areas[index].frame
    if (!nav.contains(f, hs.mouse.absolutePosition())) hs.mouse.setAbsolutePosition(f.x + f.w / 2, f.y + f.h / 2)
    s.draw(areas, index)
  }
  function emit(x, y) {
    if (!x && !y) return
    const p = hs.mouse.absolutePosition()
    if (!nav.contains(areas[selected].frame, p)) return
    // Positive wheel deltas scroll left and up.
    const event = tap.makeScrollWheelEvent(-x, -y, p.x, p.y)
    if (event) { event.flags = []; event.post() }
  }
  function tick() {
    const time = now(), dt = time - lastTime
    lastTime = time
    let gx = 0, gy = 0
    for (const [key, h] of held) {
      if (time >= h.expires) { held.delete(key); continue }
      if (time < h.since) continue
      gx += directions[key][0]
      gy += directions[key][1]
    }
    const factor = 450 * (tap.currentModifiers().includes('shift') ? 2.25 : 1) / (gx && gy ? Math.SQRT2 : 1)
    const [nextX, dx] = approach(vx, gx * factor, dt), [nextY, dy] = approach(vy, gy * factor, dt)
    vx = nextX
    vy = nextY
    rx += dx
    ry += dy
    for (const page of pages) ry += stepPage(page, time, dt)
    pages = pages.filter(page => !page.done)
    for (const step of steps) {
      const t = Math.min(1, (time - step.started) / tapTime), delivered = tapStep * (1 - (1 - t) ** 3)
      const [ux, uy] = directions[step.key]
      rx += ux * (delivered - step.delivered)
      ry += uy * (delivered - step.delivered)
      step.delivered = delivered
      step.done = t === 1
    }
    steps = steps.filter(step => !step.done)
    // Hammerspoon 2 takes lines, not pixels. Keep sub-line remainders between ticks.
    const line = 10, x = Math.round(rx / line), y = Math.round(ry / line)
    rx -= x * line
    ry -= y * line
    emit(x, y)
    if (!pages.length && !steps.length && !held.size && !vx && !vy) halt()
  }
  function jump(bottom) {
    halt()
    const bar = areas[selected].element.attributeValue('AXVerticalScrollBar')
    const edge = bar?.attributeValue(bottom ? 'AXMaxValue' : 'AXMinValue') ?? (bottom ? 1 : 0)
    if (!bar?.setAttributeValue('AXValue', edge)) emit(0, bottom ? 100000 : -100000)
  }
  function hold(key, repeated) {
    lastG = undefined
    const time = now(), expires = time + grace + (repeated ? 0 : delay)
    if (directions[key]) {
      const entry = held.get(key)
      if (repeated && entry) entry.expires = expires
      else held.set(key, { expires, since: time + (repeated ? 0 : holdAfter) })
      if (!repeated) steps.push({ key, started: time, delivered: 0 })
    } else if (repeated) {
      for (const page of pages) if (page.key === key && page.expires) page.expires = expires
    } else {
      const distance = areas[selected].frame.h * (key === 'd' ? 0.18 : -0.18)
      pages.push({ key, distance, expires, started: time, delivered: 0, speed: distance / 0.08 })
    }
    if (!timer) {
      lastTime = time
      timer = hs.timer.doEvery(1 / 120, () => s.guard(tick))
    }
  }
  s.release = key => {
    held.delete(key)
    for (const page of pages || []) if (page.key === key) page.expires = 0
  }
  s.press = (key, flags, chars, repeated) => {
    if (flags.some(f => ['cmd', 'ctrl', 'alt', 'fn'].includes(f))) return false
    const shift = flags.includes('shift')
    if (key === 'q' && !shift) {
      unwatch(releaseTap)
      releaseTap = watch(['keyDown', 'keyUp'], (event, type) => {
        if (event.keyCode !== hs.keycodes.map.q) return false
        if (type === 'keyUp') { unwatch(releaseTap); releaseTap = undefined }
        return true
      })
      s.defer(() => s.close())
    } else if (!areas) return false
    else if (key === 'tab') s.defer(() => select((selected + (shift ? -1 : 1) + areas.length) % areas.length))
    else if (directions[key] || key === 'u' || key === 'd') s.defer(() => hold(key, repeated))
    else if (key === 'g') {
      if (!repeated) s.defer(() => {
        if (shift || now() - lastG < 0.75) jump(shift)
        else lastG = now()
      })
    } else {
      const index = key && areas.findIndex(a => a.label === key)
      if (!(index >= 0)) return false
      s.defer(() => select(index))
    }
    return true
  }
  areas = await scan(s)
  if (!s.valid() || !areas.length) return s.close()
  select(areas.reduce((best, a, i) => a.size > areas[best].size ? i : best, 0))
}

function start() {
  const key = hs.hotkey.bind(['ctrl', 'alt'], 'space', () => nav.toggle('scroll', setup))
  if (!key) throw new Error('Cannot bind Ctrl+Alt+Space')
  return { stop() { unwatch(releaseTap); nav.close(); key.destroy() } }
}
module.exports = { start }
