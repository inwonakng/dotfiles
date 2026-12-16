const nav = require('./nav')
const safari = require('./safari')
const alphabet = 'asdfjklghqwertuiopzxcvbnm', limit = 400
const roles = new Set(['AXButton', 'AXLink', 'AXTextField', 'AXTextArea', 'AXSearchField', 'AXCheckBox', 'AXRadioButton',
  'AXPopUpButton', 'AXMenuButton', 'AXMenuBarItem', 'AXMenuItem', 'AXMenuItemButton', 'AXComboBox', 'AXRow', 'AXTab',
  'AXDisclosureTriangle', 'AXSlider', 'AXIncrementor', 'AXSwitch'])

async function scan(s, search) {
  const targets = [], seen = new Set(), bounds = s.win?.frame
  const pointers = !search && s.win && s.app.bundleID === 'com.apple.Safari' ? safari.scan(s.win.id, limit) : []
  function add(e, visible) {
    if (!visible || targets.length >= limit) return
    const { x, y, w, h } = visible.frame, key = [x, y, w, h].map(n => n.toFixed(1)).join(':')
    if (seen.has(key) || e.attributeValue('AXEnabled') === false) return
    seen.add(key)
    const text = search && ['AXTitle', 'AXDescription', 'AXValue', 'AXPlaceholderValue', 'AXHelp']
      .map(a => e.attributeValue(a)).filter(v => ['string', 'number'].includes(typeof v)).join('\n').toLowerCase()
    targets.push({ ...visible, text, outline: search })
  }
  for (const e of s.ax.attributeValue('AXMenuBar')?.children() || []) {
    const frame = e.frame
    if (frame) add(e, s.visible(frame))
  }
  if (bounds) {
    const root = s.win.axElement()
    for (const attr of ['AXCloseButton', 'AXMinimizeButton', 'AXZoomButton', 'AXFullScreenButton']) {
      const e = root.attributeValue(attr), frame = e?.frame
      const part = frame && nav.intersection(bounds, frame)
      if (part) add(e, s.visible(part))
    }
  }
  let viewport
  await s.walk((e, role, visible, clip, frame) => {
    if (role === 'AXWebArea') viewport ||= clip
    if (frame && (roles.has(role) || e.actionNames().includes('AXPress'))) add(e, visible)
    return targets.length < limit
  })
  if (viewport) safari.append(s, targets, await pointers, viewport, limit)
  // Expand one leaf at a time so no label is another's prefix.
  const labels = [...alphabet]
  while (labels.length < targets.length) {
    const prefix = labels.shift()
    for (const ch of alphabet) labels.push(prefix + ch)
  }
  targets.forEach((item, i) => { item.label = labels[i] })
  return targets
}

function click(s, target, flags) {
  const f = target.frame, x = f.x + f.w / 2, y = f.y + f.h / 2
  s.close()
  hs.mouse.setAbsolutePosition(x, y)
  if (flags.includes('ctrl')) return
  const right = flags.includes('shift'), tap = hs.eventtap
  if (!right && flags.includes('alt')) return tap.doubleLeftClick(x, y)
  for (const type of right ? ['rightMouseDown', 'rightMouseUp'] : ['leftMouseDown', 'leftMouseUp']) {
    const event = tap.makeMouseEvent(tap.eventTypes[type], x, y, right ? 1 : 0)
    if (!event) return
    event.flags = flags.includes('cmd') ? ['cmd'] : []
    event.post()
  }
}

async function setup(s) {
  const search = s.mode === 'search'
  let input = '', targets, matches = [], selected, prompt
  function redraw() {
    const query = input.toLowerCase()
    matches = (targets || []).filter(item => search ? item.text.includes(query) : item.label.startsWith(query))
    selected = search && matches.length ? 0 : undefined
    if (search) prompt = `Search: ${input}${!targets ? ' (scanning...)' : !matches.length ? ' (no matches)' : ''}`
    s.draw(matches, selected, prompt)
  }
  s.press = (key, flags, chars) => {
    if (!search && !targets) return false
    const modified = flags.some(f => ['cmd', 'ctrl', 'fn'].includes(f))
    if (key === 'delete') {
      if (search && modified) return false
      s.defer(() => { input = [...input].slice(0, -1).join(''); redraw() })
    } else if (!search) {
      if (key?.length !== 1 || !alphabet.includes(key)) return false
      s.defer(() => {
        input += key
        const target = matches.find(item => item.label === input)
        if (target) click(s, target, flags)
        else redraw()
      })
    } else if (key === 'tab') {
      if (modified || flags.includes('alt')) return false
      s.defer(() => {
        if (!matches.length) return
        selected = (selected + (flags.includes('shift') ? -1 : 1) + matches.length) % matches.length
        s.draw(matches, selected, prompt)
      })
    } else if (key === 'return' || key === 'padenter') {
      s.defer(() => { if (matches[selected]) click(s, matches[selected], flags) })
    } else {
      if (modified || !chars || /[\x00-\x1f\x7f\uf700-\uf8ff]/.test(chars) || key === 'forwarddelete') return false
      s.defer(() => { input += chars; redraw() })
    }
    return true
  }
  if (search) redraw()
  targets = await scan(s, search)
  if (!s.valid()) return
  if (!targets.length && !search) s.close()
  else redraw()
}

function start() {
  const hint = hs.hotkey.bind(['ctrl', 'cmd'], 'space', () => nav.toggle('hint', setup))
  const search = hs.hotkey.bind(['ctrl', 'cmd'], '/', () => nav.toggle('search', setup))
  if (!hint || !search) console.warn('Cannot bind click hints or search. Check macOS keyboard shortcuts.')
  return { stop() { nav.close(); hint?.destroy(); search?.destroy() } }
}
module.exports = { start }
