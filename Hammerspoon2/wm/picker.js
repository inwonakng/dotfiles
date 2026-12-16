const { canvas, center, text, box, blue } = require('../overlay')
const { watch, unwatch, presses } = require('../input')
const { workspaces } = require('./config')

function start(desktop, focused, select) {
  const held = new Set(), previews = new Map()
  let session
  function cancel() {
    if (!session) return
    session.layer?.destroy()
    session.release.stop()
    session.redraw?.stop()
    session = undefined
  }
  function finish() {
    const item = session?.entries[session.index]
    cancel()
    if (item) hs.timer.doAfter(0, () => select(item))
  }
  function draw(s) {
    if (session !== s) return
    const { area, entries, cols, rows, index, all, digits } = s
    const capacity = cols * rows, first = Math.floor(index / capacity) * capacity
    const page = entries.slice(first, first + capacity)
    const width = Math.min(220, Math.floor((area.w - 40) / cols)), height = all ? 164 : 146
    const w = width * Math.min(page.length, cols) + 16, h = Math.ceil(page.length / cols) * height + 62
    const frame = center(area, w, h)
    const elements = [text(`${all ? 'All workspaces' : 'Workspace ' + desktop.active.space.name} · ${index + 1}/${entries.length}`, 0, 4, w, 24),
      text(digits ? `Go to: ${digits}` : 'Tab or H J K L · number · Esc', 0, h - 24, w, 22, 12)]
    elements.unshift(box(0, 0, w, h))
    page.forEach((item, n) => {
      const x = 10 + (n % cols) * width, y = 30 + Math.floor(n / cols) * height, selected = first + n === index
      elements.push(box(x, y, width - 5, height - 5, selected ? '#365583' : '#202126'))
      const image = previews.get(item) || (item.bundle && HSImage.fromAppBundle(item.bundle))
      if (image) elements.push({ type: 'image', image, imageScaling: 'scaleProportionally', frame: { x: x + 5, y: y + 4, w: width - 15, h: 108 } })
      elements.push(text(`${first + n + 1}. ${item.window.title || item.appName}`, x + 4, y + 116, width - 13, 22, 13, selected ? blue : undefined))
      if (all) elements.push(text(`Workspace ${item.workspace?.name || '-'}`, x, y + 137, width - 5, 18, 11))
      if (!s.capture || s.requested.has(item)) return
      s.requested.add(item)
      item.window.snapshot().then(image => {
        if (session !== s) return
        previews.delete(item)
        previews.set(item, image)
        if (previews.size > 32) previews.delete(previews.keys().next().value)
        s.redraw ||= hs.timer.doAfter(0.12, () => { s.redraw = null; draw(s) })
      }).catch(() => {}) // Protected windows keep their icon or last preview.
    })
    s.layer ||= canvas(frame)
    s.layer.setFrame(frame).replaceElements(elements).show()
  }
  function open(all, backwards) {
    const current = desktop.active.space, spaces = [current]
    if (all) for (const name of workspaces.names) if (name !== current.name) spaces.push(desktop.spaces[name])
    const entries = spaces.flatMap(space => space.recent.filter(item => !item.inactive))
    if (!entries.length) return
    const area = desktop.active.area
    const cols = Math.max(1, Math.min(5, Math.floor((area.w - 40) / 180)))
    const rows = Math.max(1, Math.min(4, Math.floor((area.h - 84) / (all ? 164 : 146))))
    const index = backwards ? entries.length - 1 : entries[0] === focused() ? 1 % entries.length : 0
    const s = session = { entries, area, all, cols, rows, index, digits: '', requested: new Set(),
      capture: hs.permissions.checkScreenRecording() }
    s.release = hs.timer.doEvery(0.02, () => {
      if (!tap.isEnabled()) cancel()
      else if (!hs.eventtap.currentModifiers().includes('cmd')) finish()
    })
    hs.timer.doAfter(0, () => draw(s))
  }
  function move(key, backwards) {
    const s = session, n = s.entries.length
    if (/^\d$/.test(key)) {
      s.digits += key
      if (s.entries[Number(s.digits) - 1]) s.index = Number(s.digits) - 1
    } else {
      s.digits = ''
      if (key === 'j' || key === 'k') {
        const rows = Math.ceil(n / s.cols), row = Math.floor(s.index / s.cols)
        const next = (row + (key === 'j' ? 1 : -1) + rows) % rows
        s.index = Math.min(n - 1, next * s.cols + s.index % s.cols)
      } else if (key !== 'delete') {
        const delta = key === 'h' || (key === 'tab' && backwards) ? -1 : 1
        s.index = (s.index + delta + n) % n
      }
    }
    hs.timer.doAfter(0, () => draw(s))
  }
  // Cmd-Tab is reserved by the Dock. Intercept both halves of the keystroke.
  const tap = watch([...presses, 'keyUp', 'flagsChanged'], (e, type) => {
    if (type === 'keyUp') return held.delete(e.keyCode)
    if (type === 'flagsChanged') {
      if (session && !e.flags.includes('cmd')) finish()
      return false
    }
    if (type !== 'keyDown') { cancel(); return false }
    const flags = e.flags, ctrl = flags.includes('ctrl'), shift = flags.includes('shift')
    const key = hs.keycodes.names[e.keyCode], digit = /^\d$/.test(key)
    if (session && key === 'escape') { cancel(); held.add(e.keyCode); return true }
    const navigate = session && (['h', 'j', 'k', 'l', 'delete'].includes(key) || digit && !shift)
    if (!flags.includes('cmd') || flags.includes('alt') || (ctrl && session && !session.all) || (key !== 'tab' && !navigate)) {
      cancel()
      return false
    }
    if (digit && held.has(e.keyCode)) return true
    held.add(e.keyCode)
    if (session) move(key, shift)
    else open(ctrl, shift)
    return true
  })
  return { cancel, stop() { cancel(); unwatch(tap) } }
}
module.exports = { start }
