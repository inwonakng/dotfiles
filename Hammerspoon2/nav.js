const { canvas, box, text } = require('./overlay')
const { watch, unwatch, presses } = require('./input')
const electron = ['md.obsidian', 'com.tinyspeck.slackmacgap', 'com.microsoft.VSCode', 'com.microsoft.VSCodeInsiders']
let active

function intersection(a, b) {
  const x = Math.max(a.x, b.x), y = Math.max(a.y, b.y)
  const w = Math.min(a.x + a.w, b.x + b.w) - x, h = Math.min(a.y + a.h, b.y + b.h) - y
  if (w > 0 && h > 0) return { x, y, w, h }
}
function contains(f, p) { return p.x >= f.x && p.x < f.x + f.w && p.y >= f.y && p.y < f.y + f.h }

class Session {
  constructor(mode, app) {
    this.mode = mode
    this.app = app
    this.ax = app.axElement()
    const win = hs.window.focusedWindow()
    if (win?.pid === app.pid) this.win = win
    this.displays = hs.screen.all().map(s => s.fullFrame)
    this.layers = new Map()
    this.held = new Set()
    this.pending = []
  }

  close() {
    if (active !== this) return
    active = undefined
    unwatch(this.tap)
    this.poll?.stop()
    this.onClose?.()
    for (const layer of this.layers.values()) layer.destroy()
  }

  valid() {
    if (active !== this) return false
    const win = hs.window.focusedWindow()
    if (!this.tap.isEnabled() || hs.eventtap.isSecureInputEnabled() || hs.application.frontmost()?.pid !== this.app.pid ||
        (win && win.id !== this.win?.id)) {
      this.close()
      return false
    }
    return true
  }

  guard(fn) {
    if (active !== this) return
    try { return fn() } catch (error) { this.close(); console.error(String(error)) }
  }

  // Do not run AX requests or inject clicks inside a suppressing event tap.
  defer(fn) {
    this.pending.push(fn)
    if (this.pending.length > 1) return
    hs.timer.doAfter(0, () => this.guard(() => {
      if (!this.valid()) return
      for (const action of this.pending.splice(0)) {
        if (active !== this) break
        action()
      }
    }))
  }

  visible(bounds) {
    let best
    for (const display of this.displays) {
      const frame = intersection(bounds, display)
      if (frame && (!best || frame.w * frame.h > best.frame.w * best.frame.h)) best = { frame, display }
    }
    return best
  }

  async walk(visit) {
    const root = this.win?.axElement(), bounds = this.win?.frame
    if (!root || !bounds) return
    const stack = [[root, bounds]]
    let deadline = Date.now() + 8
    while (stack.length) {
      if (Date.now() >= deadline) {
        await new Promise(resolve => hs.timer.doAfter(0.001, resolve))
        if (!this.valid()) return
        deadline = Date.now() + 8
      }
      const [e, inherited] = stack.pop(), role = e.role
      if (!role) continue
      const frame = e.frame, clip = frame ? intersection(frame, inherited) : inherited
      const visible = clip && this.visible(clip)
      if (!visible) continue
      if (visit(e, role, visible, clip, frame) === false) return
      let children
      if (role === 'AXTable' || role === 'AXOutline') children = e.attributeValue('AXVisibleRows')
      children ||= e.attributeValue('AXVisibleChildren') || e.children()
      for (let i = children.length - 1; i >= 0; i--) stack.push([children[i], clip])
    }
  }

  draw(items, selected, prompt) {
    const scroll = this.mode === 'scroll', color = scroll ? '#298cff' : '#ffd45f'
    const main = this.win?.frame && this.visible(this.win.frame)?.display || this.displays[0]
    for (const display of this.displays) {
      const elements = [], badges = [], used = []
      items.forEach((item, i) => {
        if (display !== item.display) return
        const { frame, label } = item, x = frame.x - display.x, y = frame.y - display.y
        if (item.outline || i === selected) elements.push({ type: 'rectangle', action: 'stroke',
          strokeWidth: i === selected ? 3 : 1.5, strokeColor: color, frame: { x, y, w: frame.w, h: frame.h } })
        if (!label) return
        const w = label.length * 8 + 8, h = 17
        let badge
        for (const [dx, dy] of [[0, 0], [frame.w - w, 0], [0, frame.h - h], [0, -h], [0, h], [w, 0]]) {
          badge = { x: Math.max(0, Math.min(x + dx, display.w - w)), y: Math.max(0, Math.min(y + dy, display.h - h)), w, h }
          if (!used.some(other => intersection(other, badge))) break
        }
        used.push(badge)
        badges.push(box(badge.x, badge.y, w, h, color, 4), text(label, badge.x, badge.y + 1, w, h, 11, scroll ? '#ffffff' : '#191919'))
      })
      if (prompt && display === main) {
        const w = Math.min(display.w, Math.max(180, 18 + prompt.length * 8)), x = (display.w - w) / 2
        badges.push(box(x, display.h - 64, w, 22, color), text(prompt, x, display.h - 62, w, 20, 12, '#191919'))
      }
      let layer = this.layers.get(display)
      if (!elements.length && !badges.length) { layer?.hide(); continue }
      if (!layer) {
        layer = canvas(display)
        this.layers.set(display, layer)
      }
      layer.replaceElements([...elements, ...badges]).show()
    }
  }
}

function toggle(mode, setup) {
  const previous = active?.mode
  active?.close()
  const app = hs.application.frontmost()
  if (previous === mode || !app || hs.eventtap.isSecureInputEnabled()) return
  const s = active = new Session(mode, app)
  s.guard(() => {
    if (!s.ax) return s.close()
    s.tap = watch([...presses, 'keyUp'], (event, type) => s.guard(() => {
      if (type !== 'keyDown' && type !== 'keyUp') { s.defer(() => s.close()); return false }
      const code = event.keyCode, key = hs.keycodes.names[code]
      if (type === 'keyUp') {
        if (!s.held.delete(code)) return false
        s.defer(() => s.release?.(key))
        return true
      }
      if (key === 'escape') { s.defer(() => s.close()); return true }
      const handled = s.press?.(key, event.flags, event.characters, s.held.has(code))
      if (handled) s.held.add(code)
      return handled
    }))
    s.poll = hs.timer.doEvery(0.05, () => s.guard(() => s.valid()))
    if (electron.includes(app.bundleID) || app.bundleID?.startsWith('com.google.Chrome')) {
      if (s.ax.attributeValue('AXManualAccessibility') !== true) s.ax.setAttributeValue('AXManualAccessibility', true)
    }
    setup(s).catch(error => { s.close(); console.error(String(error)) })
  })
}
module.exports = { toggle, intersection, contains, close: () => active?.close() }
