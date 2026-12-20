const { canvas, center, box, text, notice } = require('./overlay')
const { watch, unwatch, presses } = require('./input')
const { appID } = require('./rex')
const { servers } = require('./rex-servers')
const { tree } = require('./rex-tree')

const rowHeight = 26, resultsY = 54, fixedHeight = resultsY + 64
const foreground = '#d7dbe7', muted = '#98a2ba', blue = '#91bdff', gold = '#ffda80'
const colors = { error: '#ff8080', blocked: gold, working: blue, done: '#a6d189' }
const frames = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
const font = { textFont: 'Menlo-Regular', textSize: 14 }
const search = HSImage.fromSymbol('magnifyingglass')

function folderIcon() {
  const frame = { x: 0, y: 0, w: 16, h: 16 }, icon = canvas(frame)
  try {
    icon.appendElements([{ type: 'image', image: HSImage.fromSymbol('folder'), frame },
      { ...box(0, 0, 16, 16, muted, 0), compositeRule: 'sourceAtop' }])
    return icon.imageFromCanvas()
  } finally { icon.destroy() }
}
const folder = folderIcon()

function closePrompt(row) {
  if (row.kind === 'tab') return `Close tab "${row.label}"?  ${row.children.map(p => p.label).join(', ')}`
  const tabs = row.children.length
  if (!tabs) return `Close empty session "${row.label}"?`
  const panes = row.children.reduce((n, tab) => n + Object.keys(tab.children).length, 0)
  return `Close session "${row.label}"?  ${tabs} tab${tabs === 1 ? '' : 's'}, ${panes} pane${panes === 1 ? '' : 's'}`
}

function draw(s) {
  const { w, h, layer, rows, limit, cursor, showNumbers, query } = s
  const elements = [box(0, 0, w, h, '#191b23', 12), box(10, 10, w - 20, 32, '#7199ce', 7),
    box(11, 11, w - 22, 30, '#242b39', 6)]
  function line(value, x, y, width, color = muted) {
    const element = { ...text(value, x, y, width, 21, 14, color, 'left'), ...font }
    elements.push(element)
    return element
  }
  if (search) elements.push({ type: 'image', image: search, frame: { x: 18, y: 17, w: 18, h: 18 } })
  s.input = elements.length
  line(query + (s.caret ? '▏' : ' '), 42, 17, w - 62, foreground).textLineBreak = 'truncateHead'
  if (!query) line('Search sessions, tabs, panes...', 47, 17, w - 67)
  const gutter = showNumbers ? String(s.numbered.length).length * 9 + 8 : 0
  const index = cursor ?? 0
  s.top = Math.max(0, index - limit + 1, Math.min(s.top, index, rows.length - limit))
  s.spinners = []
  for (let i = s.top; i < Math.min(rows.length, s.top + limit); i++) {
    const row = rows[i], y = resultsY + (i - s.top) * rowHeight
    let x = 18 + row.depth * 22 + gutter
    if (i === cursor) elements.push(box(10, y - 4, w - 20, rowHeight, '#354665', 4))
    if (row.target) {
      if (showNumbers) line(row.number, 18, y, gutter, blue)
      line(row.branch ? (row.open ? '▾' : '▸') : '·', x, y, 18)
      if (colors[row.status]) elements.push(box(w - 100, y + 5, 8, 8, colors[row.status], 4))
      line(row.kind, w - 82, y, 70)
      x += 18
    } else if (!row.host.live) {
      if (row.host.reader) {
        s.spinners.push(elements.length)
        line(frames[s.frame], w - 104, y, 18, blue)
      }
      line(row.host.reader ? 'loading' : 'offline', w - 82, y, 70)
    }
    const { label, marks } = row, width = w - x - 108
    line(label, x, y, width, row.target ? foreground : row.host.live ? blue : muted)
    if (folder && row.folderAt) {
      const offset = layer.minimumTextSize(font, label.slice(0, row.folderAt)).w
      if (offset + 16 <= width) elements.push({ type: 'image', image: folder,
        frame: { x: x + offset, y, w: 16, h: 16 } })
    }
    // Canvas text has a single colour. Overdraw matched glyphs at their measured offsets.
    for (const pos of marks) {
      const offset = pos ? layer.minimumTextSize(font, label.slice(0, pos)).w : 0
      if (offset + 9 <= width) line(label[pos], x + offset, y, width - offset, gold)
    }
  }
  if (!rows.length) line('No matches', 18, resultsY, w - 36)
  const row = rows[cursor]
  let status = `↑↓: move   Tab: fold   Shift-Tab: ${s.canExpand ? 'expand' : 'collapse'} all   Ctrl-U/D: half page`
  let actions = 'Enter: select   Esc: quit'
  if (row && row.kind !== 'pane') actions = `Enter: select   Ctrl-X: close ${row.kind}   Esc: quit`
  if (s.confirm) {
    status = closePrompt(row)
    actions = 'Enter/y: close   Esc/n: cancel'
  } else if (showNumbers) {
    status = s.digits && !row ? `No entry ${s.digits}` : 'Cmd + number: highlight'
    actions = 'Release Cmd, then Enter: select'
  }
  line(status, 18, h - 52, w - 36, s.confirm ? gold : muted)
  line(actions, 18, h - 30, w - 36, s.confirm ? foreground : muted)
  layer.replaceElements(elements).show()
}

function move(s, step, page) {
  if (s.cursor == null) return
  const { rows, cursor } = s
  let i = cursor
  if (page) {
    i = Math.max(0, Math.min(rows.length - 1, i + step * Math.floor(s.limit / 2)))
    while (!rows[i].target && rows[i + step]) i += step
    while (!rows[i].target) i -= step
    s.top += i - cursor
  } else {
    do { i = (i + step + rows.length) % rows.length } while (!rows[i].target)
  }
  s.cursor = i
  s.preferred = rows[i].key
  draw(s)
}

function start() {
  let state
  const connections = servers(update)
  function update() {
    const s = state
    // Don't renumber targets mid-chord or transfer confirmation to a changed layout.
    if (!s || s.digits) return
    Object.assign(s, tree(connections.hosts, s))
    s.canExpand = s.rows.some(r => r.target && r.branch && !r.open)
    const row = s.rows[s.cursor]
    if (s.confirm && (row?.key !== s.confirm.key || row.host !== s.confirm.host || !row.host.live ||
        row.revision !== s.confirm.revision)) s.confirm = null
    draw(s)
  }
  function close() {
    if (!state) return
    unwatch(state.tap)
    state.spin?.stop()
    state.blink?.stop()
    state.layer.destroy()
    state = null
  }
  function keypress(event, type) {
    const s = state
    if (type === 'keyUp') return s.held.delete(event.keyCode)
    const flags = event.flags, cmd = flags.includes('cmd'), ctrl = flags.includes('ctrl')
    const shift = flags.includes('shift'), alt = flags.includes('alt')
    const row = s.rows[s.cursor]
    function clearNumber() {
      s.digits = ''
      if (row) s.preferred = row.key
      update()
    }
    if (type === 'flagsChanged') {
      if (cmd !== s.showNumbers) {
        s.showNumbers = cmd
        if (!cmd && s.digits) clearNumber()
        else draw(s)
      }
      return false
    }
    if (type !== 'keyDown') { close(); return false }
    const key = hs.keycodes.names[event.keyCode], enter = key === 'return' || key === 'padenter'
    const repeat = s.held.has(event.keyCode), cancel = key === 'escape' || (ctrl && key === 'c')
    s.held.add(event.keyCode)
    if (repeat && (enter || s.confirm || cmd || (ctrl && key === 'x'))) return true
    if (s.confirm) {
      if (cancel || key === 'n') {
        s.confirm = null
        draw(s)
      } else if ((enter || key === 'y') && !cmd && !ctrl && !alt) {
        const target = { ...row.target, revision: row.revision, ['close_' + row.kind]: true }
        if (connections.send(row.host, target)) {
          const peers = s.rows.filter(r => r.kind === row.kind), i = peers.indexOf(row)
          s.preferred = (peers[i + 1] || peers[i - 1])?.key
        }
        s.confirm = null
        update()
      }
    } else if (cancel) close()
    else if (cmd && !ctrl && !alt && !shift && /^\d$/.test(key)) {
      s.showNumbers = true
      s.digits += key
      s.cursor = s.numbered[Number(s.digits) - 1]
      draw(s)
    } else if (cmd && key === 'delete') clearNumber()
    else if (cmd) { close(); return false }
    else if (enter) {
      if (row && connections.send(row.host, row.target)) close()
    } else if (ctrl && key === 'x' && !alt && !shift) {
      if (row && row.kind !== 'pane') {
        if (!row.host.live) notice(`Cannot close a ${row.kind} while ${row.host.label} is reconnecting`)
        else if (row.revision == null) notice('Session layout unavailable')
        else {
          s.confirm = row
          s.preferred = row.key
          draw(s)
        }
      }
    } else if (key === 'up' || key === 'down' || (ctrl && (key === 'p' || key === 'n'))) {
      move(s, key === 'up' || key === 'p' ? -1 : 1)
    } else if (ctrl && (key === 'u' || key === 'd')) move(s, key === 'u' ? -1 : 1, true)
    else if (key === 'tab' && shift) {
      s.expanded.clear()
      s.expandAll = s.canExpand
      s.preferred = !s.expandAll && row?.kind === 'pane' ? row.parent.key : row?.key
      update()
    } else if (key === 'tab') {
      const branch = row?.branch ? row : row?.parent
      if (branch?.target) {
        s.expanded.set(branch.key, !branch.open)
        s.preferred = branch.key
        update()
      }
    } else if (key === 'left' || key === 'right') {
      if (row) {
        const right = key === 'right'
        if (row.branch && right !== row.open) {
          s.expanded.set(row.key, right)
          s.preferred = row.key
        } else if (right && row.open) s.preferred = s.rows[s.cursor + 1].key
        else if (!right && row.parent.target) s.preferred = row.parent.key
        update()
      }
    } else {
      if (key === 'delete') s.query = Array.from(s.query).slice(0, -1).join('')
      else {
        const str = event.characters
        if (ctrl || !str || /[\x00-\x1f\x7f\uf700-\uf8ff]/.test(str)) return true
        s.query += str
      }
      s.caret = true
      s.expanded.clear()
      s.expandAll = false
      s.preferred = null
      update()
    }
    return true
  }
  function open(_, params) {
    const win = hs.window.focusedWindow()
    if (win?.application?.bundleID !== appID || hs.application.frontmost()?.bundleID !== appID) return
    close()
    connections.start()
    const area = win.frame, w = Math.min(700, area.w - 30)
    const limit = Math.max(3, Math.min(18, Math.floor((area.h - fixedHeight - 32) / rowHeight)))
    const h = fixedHeight + limit * rowHeight
    const s = state = { layer: canvas(center(area, w, h)), w, h, limit, top: 0, current: params.block,
      expanded: new Map(), query: '', digits: '', held: new Set(), frame: 0, caret: true,
      showNumbers: hs.eventtap.currentModifiers().includes('cmd') }
    try {
      update()
      s.tap = watch([...presses, 'keyUp', 'flagsChanged'], keypress)
      s.blink = hs.timer.doEvery(0.5, () => {
        if (!s.tap.isEnabled()) { close(); return }
        s.caret = !s.caret
        s.layer.setElementAttribute(s.input, 'text', s.query + (s.caret ? '▏' : ' '))
      })
      s.spin = hs.timer.doEvery(0.08, () => {
        s.frame = (s.frame + 1) % frames.length
        for (const i of s.spinners) s.layer.setElementAttribute(i, 'text', frames[s.frame])
      })
    } catch (error) {
      close()
      notice(`Cannot open Rex picker: ${error}`)
    }
  }
  function deactivate(app) { if (app?.bundleID === appID) close() }
  function terminate(app) {
    if (app?.bundleID !== appID) return
    close()
    connections.stop()
  }
  hs.urlevent.bind('rex-picker', open)
  hs.application.on('didDeactivate', deactivate)
  hs.application.on('didTerminate', terminate)
  return { stop() {
    close()
    connections.stop()
    hs.application.off('didDeactivate', deactivate)
    hs.application.off('didTerminate', terminate)
    hs.urlevent.bind('rex-picker', null)
  } }
}

module.exports = { start }
