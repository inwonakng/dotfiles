const { workspaces, layout } = require('./config')
const { watch, unwatch, presses } = require('../input')
const { panel, notice, pretty, jsonPanel } = require('../overlay')
const { menu } = require('./hud')
const directions = [['h', -1, 0], ['j', 0, 1], ['k', 0, -1], ['l', 1, 0]]

function start(desktop, { select, render, inspect, reload, toggleMode, summon, picker, log }) {
  const keys = [], resize = hs.hotkey.createModal()
  const current = () => desktop.active.space
  let panels = [], resizing, modal, leader, delay
  function clear() {
    for (const canvas of panels) canvas.destroy()
    panels = []
  }
  function hide() {
    clear()
    modal?.destroy()
    modal = undefined
    delay?.stop()
    delay = leader = undefined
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
    if (resizing) {
      const { area, space } = desktop.active, item = space.latest(), bsp = space.mode === 'bsp'
      if (item !== resizing.item || item.column !== resizing.column) return hide()
      clear()
      const width = bsp ? space.frames(area).get(item).w / area.w : item.column.width
      panels.push(panel([`Resize ${space.name} · ${space.mode} · ${Math.round(width * 100)}% wide`,
        bsp ? 'H J K L expand · Shift to shrink' : 'H narrower · L wider',
        'Return or Q to accept · Esc to cancel'], area, 380, true))
    } else if (leader && !delay) {
      clear()
      const { title, groups, footer } = commands()
      panels.push(menu(desktop.active, title, leader, groups, footer))
    }
  }

  function commands() {
    const { space, area } = desktop.active
    const row = (key, label, run, enabled = true, active = false) => ({ key, label, run, enabled, active })
    const group = (title, ...rows) => ({ title, rows })
    const submenu = (key, label, enabled = true) => ({ key, label, enabled, submenu: true })
    const popup = (key, label, target) => row(key, label, () => summon(target).catch(error => {
      console.error(String(error))
      notice('Cannot summon ' + target + ': ' + String(error).slice(0, 100))
    }))
    const rex = group('Rex', popup('a', 'Agents', 'agents'), popup('q', 'Scratch', 'scratch'), popup('c', 'Chat', 'chat'))
    const footer = [row('R', 'Reload', reload), row('d', 'Displays', identify), submenu('?', 'All shortcuts')]
    const toggle = row('3', space ? 'Disable tiling' : 'Enable tiling', toggleMode)
    const windows = row('tab', 'All windows', () => picker.open(true), !!picker)
    if (!space) {
      if (leader === 'C-w ?') return { title: 'Shortcuts', groups: [
        group('Windows', row('Cmd Tab', 'Windows'), row('Alt Shift d', 'Inspect'), row('C-w C-w', 'Send Ctrl-W')),
      ] }
      return { title: 'Window manager', groups: [group('Windows', windows, toggle), rex], footer }
    }
    const item = space.latest(), bsp = space.mode === 'bsp'
    const tiled = !!item?.column, split = bsp && space.recent.filter(i => !i.inactive && i.column).length > 1
    const join = [], extract = []
    if (tiled) for (const [key, x, y] of directions) {
      const edge = { h: 'Left', j: 'Down', k: 'Up', l: 'Right' }[key]
      if ((bsp || x) && space.neighbor(item, x, y, area)) {
        join.push(row(key, edge, () => { space.join(item, x, y, area); render() }))
      }
      if (bsp && space.bsp.canExtract(item, x, y)) {
        extract.push(row(key, edge, () => { space.bsp.extract(item, x, y); render() }))
      }
    }
    if (leader === 'C-w s' || leader === 'C-w e') {
      const stack = leader === 'C-w s'
      return { title: stack ? 'Stack' : 'Extract', groups: [group('Direction', ...(stack ? join : extract))] }
    }
    if (leader === 'C-w ?') return { title: 'Shortcuts', groups: [
      group('Windows', row('Alt hjkl', 'Focus'), row('Alt Shift hjkl', 'Move'), row('Alt f', 'Switch layer'),
        row('Alt z', 'Zoom'), row('Alt e', 'Finder'), row('Alt Shift d', 'Inspect'), row('C-w C-w', 'Send Ctrl-W'),
        bsp ? row('Alt \\', 'Rotate split') : row('Alt Shift -/=', 'Width')),
      group('Workspaces', row('Alt ID', 'Switch'), row('Alt Shift ID', 'Send'), row('Alt Tab', 'Previous'),
        row('Alt [ ]', 'Display'), row('Alt Shift [ ]', 'Send to display'), row('Alt Ctrl [ ]', 'Swap displays'),
        row('Cmd Tab', 'Windows'), row('Ctrl Cmd Tab', 'All windows')),
    ] }
    const mode = (key, name, label) => row(key, label, () => { space.setMode(name); render() }, true, space.mode === name)
    return { title: 'Window manager', groups: [
      group('Windows', windows,
        row('w', 'Workspace windows', () => picker.open(false), !!picker && !!item),
        row('r', 'Resize', () => startResize(item), tiled && !item.zoom && (!bsp || split)),
        row('f', item?.floating ? 'Tile window' : 'Float window', () => toggleFloat(space, item), !!item),
        row('z', item?.zoom ? 'Unzoom' : 'Zoom', () => zoom(space, item), !!item)),
      group('Layout', row('b', bsp ? 'Balance' : 'Reset width', () => {
        if (bsp) space.bsp.balance(area)
        else item.column.width = space.defaultWidth
        render()
      }, bsp ? split : tiled), submenu('s', 'Stack…', !!join.length),
      bsp ? submenu('e', 'Extract…', !!extract.length) : row('e', 'Detach row', () => {
        space.move(item, 1, 0, area); render()
      }, item?.column?.length > 1), mode('1', 'scrolling', 'Scrolling'), mode('2', 'bsp', 'BSP'), toggle),
      rex,
    ], footer }
  }

  // Let the second Ctrl-W pass through unchanged, including its key-up.
  const held = new Set()
  const tap = watch([...presses, 'keyUp'], (event, type) => {
    if (type === 'keyUp') return held.delete(event.keyCode)
    if (type !== 'keyDown') { if (leader) hide(); return false }
    const { keyCode, flags } = event
    if (held.has(keyCode)) return true
    const shift = flags.includes('shift'), ctrl = flags.includes('ctrl')
    const other = flags.some(f => ['cmd', 'alt', 'fn'].includes(f))
    if (!leader) {
      if (keyCode !== hs.keycodes.map.w || !ctrl || shift || other || picker?.active()) return false
      hide()
      leader = 'C-w'
      delay = hs.timer.doAfter(0.15, () => { delay = undefined; refresh() })
    } else {
      if (other || ctrl) { hide(); return false }
      if (keyCode === hs.keycodes.map.escape) { hide(); held.add(keyCode); return true }
      const name = hs.keycodes.names[keyCode]
      const key = shift ? ({ '/': '?', r: 'R' })[name] : name
      const { groups, footer = [] } = commands()
      const command = groups.flatMap(g => g.rows).concat(footer).find(r => r.key === key && r.enabled)
      if (command?.submenu) {
        leader += ' ' + key
        refresh()
      } else {
        hide()
        command?.run()
      }
    }
    held.add(keyCode)
    return true
  })
  function bind(mods, key, action) {
    const hk = hs.hotkey.bind(mods, key, () => {
      hide()
      action(current(), current()?.latest(), desktop.active.area)
    })
    if (hk) keys.push(hk)
    else console.warn(`Cannot bind ${mods.join('+')}+${key}`)
  }
  function switchTo(space, follow = false) {
    if (!space) return
    const item = current().latest()
    if (follow && item && item.workspace !== space) {
      const from = item.workspace.name
      space.add(item, true)
      log('move', item, 'reason=shortcut from=' + from)
    }
    desktop.show(space)
    select(space.latest())
  }
  function width(column, delta) {
    const { minWidth, maxWidth } = layout.scrolling
    column.width = Math.min(maxWidth, Math.max(minWidth, column.width + delta))
  }
  const alt = ['alt'], shift = ['alt', 'shift'], ctrl = ['alt', 'ctrl']
  const controls = { hide, refresh, stop() { unwatch(tap); hide(); resize.destroy(); keys.forEach(key => key.destroy()) } }
  bind(shift, 'd', details)
  if (!current()) return controls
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
  bind(alt, '\\', (s, i) => { if (i && s.mode === 'bsp') { s.bsp.rotate(i); render() } })
  function startResize(item) {
    resizing = { item, column: item.column, width: item.column.width, original: new Map() }
    refresh()
    resize.enter()
  }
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
  bind(alt, 'e', (s, first) => {
    const hideFinder = first?.bundle === 'com.apple.finder'
    const other = s.recent.find(i => !i.inactive && (i.bundle === 'com.apple.finder') !== hideFinder)
    if (other) select(other)
    else if (!hideFinder) hs.osascript.applescript('tell application "Finder" to make new Finder window\ntell application "Finder" to activate')
      .then(result => { if (!result.success) notice('Cannot open Finder') })
  })
  bind(alt, 'f', (s, i) => { const other = i && s.latest(!i.floating); if (other) select(other) })
  function toggleFloat(s, i) {
    i.summoned = i.popupSize = undefined
    i.zoom = false
    i.floating = !i.floating
    s.add(i, true)
    log('reclassify', i, 'reason=toggle')
    select(i)
  }
  function zoom(_, i) { if (i) { i.zoom = !i.zoom; render() } }
  bind(alt, 'z', zoom)
  for (const [key, step] of [['=', 1], ['-', -1]]) {
    bind(shift, key, (s, i) => {
      if (s.mode === 'scrolling' && i?.column) { width(i.column, step * layout.resizeStep); render() }
    })
  }
  return controls
}
module.exports = { start }
