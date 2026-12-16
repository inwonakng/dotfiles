const { workspaces, layout } = require('./config')
const { watch, unwatch, presses } = require('../input')
const { panel, notice, pretty, jsonPanel } = require('../overlay')
const directions = [['h', -1, 0], ['j', 0, 1], ['k', 0, -1], ['l', 1, 0]]

function start(desktop, select, render, inspect) {
  const keys = [], resize = hs.hotkey.createModal()
  const current = () => desktop.active.space
  let panels = [], resizing, modal, dismiss
  function clear() {
    for (const canvas of panels) canvas.destroy()
    panels = []
  }
  function hide() {
    clear()
    modal?.destroy()
    modal = undefined
    unwatch(dismiss)
    dismiss = undefined
    if (resizing) resize.exit()
    resizing = undefined
  }
  function identify() {
    modal = hs.hotkey.createModal().bind([], 'escape', hide)
    desktop.displays.forEach((d, i) => {
      const key = String((i + 1) % 10)
      function copy() {
        hide()
        notice(hs.pasteboard.writeString(d.id) ? `Copied display ${i + 1} UUID` : 'Could not copy UUID')
      }
      if (i < 10) modal.bind([], key, copy)
      const p = panel([`${i + 1}: ${d.name}`, `${d.alias || 'Unconfigured'} · ${d.full.w}x${d.full.h}`, d.id,
        `${i < 10 ? `Press ${key} or click` : 'Click'} to copy UUID · Esc to cancel`], d.area, 430)
      panels.push(p.ignoreMouseEvents(false).clickActivating(false).canvasMouseEvents(false, true, false, false)
        .mouseCallback((_, event) => { if (event === 'mouseUp') copy() }))
    })
    modal.enter()
  }
  function details() {
    const info = inspect()
    if (!info) return notice('No focused window')
    const json = pretty(JSON.parse(JSON.stringify(info, (_, v) => v === undefined ? null : v)))
    function copy() {
      hide()
      notice(hs.pasteboard.writeString(json) ? 'Copied window info' : 'Could not copy window info')
    }
    modal = hs.hotkey.createModal().bind([], 'escape', hide).bind([], 'q', hide).bind([], 'return', copy)
    panels.push(jsonPanel(`${info.app} · window ${info.id}`, json, 'Return to copy JSON · Esc or Q to dismiss',
      desktop.active.area))
    modal.enter()
  }
  function refresh() {
    const { area, space } = desktop.active, item = space.latest(), bsp = space.mode === 'bsp'
    if (resizing) {
      if (item !== resizing.item || item.column !== resizing.column) return hide()
      clear()
      const width = bsp ? space.frames(area).get(item).w / area.w : item.column.width
      panels.push(panel([`Resize ${space.name} · ${space.mode} · ${Math.round(width * 100)}% wide`,
        bsp ? 'H J K L expand · Shift to shrink' : 'H narrower · L wider',
        'Return or Q to accept · Esc to cancel'], area, 380, true))
    } else if (dismiss) {
      clear()
      const available = directions.filter(([, x, y]) => item && space.neighbor(item, x, y, area)).map(([k]) => k.toUpperCase())
      panels.push(panel([`Workspace ${space.name} · ${space.mode} · ${item?.appName || 'Empty'}`,
        `Alt + H J K L: focus (available: ${available.join(' ') || 'none'})`,
        'Add Shift to move, Ctrl to join' + (bsp ? ', Ctrl Shift to extract' : ''),
        'Alt Ctrl R: resize · Alt Ctrl B: balance or reset width',
        bsp ? 'Alt \\: rotate split' : 'Alt Ctrl E: detach row · Alt Shift -/=: adjust width',
        'Alt Z: zoom · Alt F: switch layer · Alt Shift F: toggle float',
        `Alt + ID: switch · Add Shift to send · ${workspaces.names}`,
        'Alt Tab: previous · Alt [ / ]: display · Add Ctrl to swap',
        'Alt Ctrl 1 / 2: scrolling / BSP · Alt Ctrl D: identify displays',
        'Alt Shift D: inspect focused window',
        'Alt Ctrl Shift R: reload · Alt Shift /: guide · Esc to dismiss'], area, 590))
    }
  }
  function guide() {
    if (dismiss) return hide()
    hide()
    dismiss = watch(presses, (event, type) => {
      const escape = type === 'keyDown' && event.keyCode === hs.keycodes.map.escape
      if (type !== 'keyDown' || escape || event.flags.includes('cmd')) hide()
      return escape
    })
    refresh()
  }
  function bind(mods, key, action) {
    const hk = hs.hotkey.bind(mods, key, () => {
      if (action !== guide) hide()
      action(current(), current().latest(), desktop.active.area)
    })
    if (hk) keys.push(hk)
    else console.warn(`Cannot bind ${mods.join('+')}+${key}`)
  }
  function switchTo(space, follow = false) {
    if (!space) return
    const item = current().latest()
    if (follow && item && item.workspace !== space) space.add(item, true)
    desktop.show(space)
    select(space.latest())
  }
  function width(column, delta) {
    const { minWidth, maxWidth } = layout.scrolling
    column.width = Math.min(maxWidth, Math.max(minWidth, column.width + delta))
  }
  const alt = ['alt'], shift = ['alt', 'shift'], ctrl = ['alt', 'ctrl']
  for (const name of workspaces.names) {
    bind(alt, name.toLowerCase(), () => switchTo(desktop.spaces[name]))
    bind(shift, name.toLowerCase(), () => switchTo(desktop.spaces[name], true))
  }
  bind(alt, 'tab', () => switchTo(desktop.active.previous))
  for (const [key, step] of [['[', -1], [']', 1]]) {
    bind(alt, key, () => switchTo(desktop.adjacent(step).space))
    bind(shift, key, (_, i) => { if (i && desktop.displays.length > 1) switchTo(desktop.adjacent(step).space, true) })
    bind(ctrl, key, (_, i) => { if (desktop.swapAdjacent(step)) select(i) })
  }
  bind(ctrl, '1', s => { s.setMode('scrolling'); render() })
  bind(ctrl, '2', s => { s.setMode('bsp'); render() })
  bind(alt, '\\', (s, i) => { if (i && s.mode === 'bsp') { s.bsp.rotate(i); render() } })
  bind(ctrl, 'd', identify)
  bind(shift, '/', guide)
  bind(shift, 'd', details)
  bind(ctrl, 'b', (s, i, area) => {
    if (s.mode === 'bsp') s.bsp.balance(area)
    else if (i?.column) i.column.width = s.defaultWidth
    render()
  })
  bind(ctrl, 'r', (_, item) => {
    if (!item?.column || item.zoom) return
    resizing = { item, column: item.column, width: item.column.width, original: new Map() }
    refresh()
    resize.enter()
  })
  resize.bind([], 'return', hide).bind([], 'q', hide).bind([], 'escape', () => {
    for (const [node, ratio] of resizing.original) node.ratio = ratio
    resizing.column.width = resizing.width
    hide()
    render()
  })
  for (const [key, dx, dy] of directions) {
    bind(alt, key, (s, i, area) => {
      const other = i && s.neighbor(i, dx, dy, area)
      if (other) select(other)
    })
    bind(shift, key, (s, i, area) => { if (i) { s.move(i, dx, dy, area); render() } })
    bind(ctrl, key, (s, i, area) => { if (i) { s.join(i, dx, dy, area); render() } })
    bind([...ctrl, 'shift'], key, (s, i) => { if (s.mode === 'bsp' && i?.leaf) { s.bsp.extract(i, dx, dy); render() } })
    for (const shrink of [false, true]) {
      function adjust() {
        if (!resizing) return
        if (current().mode === 'bsp') current().bsp.resize(resizing.item, dx, dy, shrink ? -layout.resizeStep : layout.resizeStep, resizing.original)
        else width(resizing.column, dx * layout.resizeStep)
        render()
      }
      resize.bind(shrink ? ['shift'] : [], key, adjust, null, adjust)
    }
  }
  bind(ctrl, 'e', (s, i, area) => { if (s.mode === 'scrolling' && i?.column?.length > 1) { s.move(i, 1, 0, area); render() } })
  bind(alt, 'e', (s, first) => {
    const hideFinder = first?.bundle === 'com.apple.finder'
    const other = s.recent.find(i => !i.inactive && (i.bundle === 'com.apple.finder') !== hideFinder)
    if (other) select(other)
    else if (!hideFinder) hs.osascript.applescript('tell application "Finder" to make new Finder window\ntell application "Finder" to activate')
      .then(result => { if (!result.success) notice('Cannot open Finder') })
  })
  bind(alt, 'f', (s, i) => { const other = i && s.latest(!i.floating); if (other) select(other) })
  bind(shift, 'f', (s, i) => {
    if (!i) return
    i.summoned = i.popupSize = undefined
    i.zoom = false
    i.floating = !i.floating
    s.add(i, true)
    select(i)
  })
  bind(alt, 'z', (_, i) => { if (i) { i.zoom = !i.zoom; render() } })
  for (const [key, step] of [['=', 1], ['-', -1]]) {
    bind(shift, key, (s, i) => {
      if (s.mode === 'scrolling' && i?.column) { width(i.column, step * layout.resizeStep); render() }
    })
  }
  return { hide, refresh, stop() { hide(); resize.destroy(); keys.forEach(key => key.destroy()) } }
}
module.exports = { start }
