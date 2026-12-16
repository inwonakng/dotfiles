const { canvas, center, text, box, blue } = require('../overlay')
const { watch, unwatch, presses } = require('../input')
const { workspaces } = require('./config')

const previewH = 110, minCardW = 80, maxCardW = 300, gap = 8, padding = 10
const headerH = 30, footerH = 22, maxRows = 4, radius = 8, cacheLimit = 32

// Size each card by its window's aspect ratio and wrap cards into rows.
function packRows(sizes, maxWidth) {
  const rows = [{ items: [], width: 0 }], cards = []
  sizes.forEach((size, index) => {
    const ratio = size.w > 0 && size.h > 0 ? size.w / size.h : 208 / previewH
    // Keep extreme portrait/wide windows usable without dominating a row.
    const width = Math.min(maxWidth, Math.max(minCardW, Math.min(maxCardW, Math.round(previewH * ratio))))
    let row = rows[rows.length - 1]
    if (row.items.length && row.width + gap + width > maxWidth) rows.push(row = { items: [], width: 0 })
    const offset = row.items.length ? row.width + gap : 0
    cards[index] = { width, offset, row: rows.length - 1 }
    row.items.push(index)
    row.width = offset + width
  })
  return { rows, cards }
}

function arrange(sizes, area, all, persistent) {
  const cardH = 148 + (all ? 16 : 0), available = area.w - padding * 2 - 24, comfortable = Math.min(856, available)
  const rowLimit = Math.max(1, Math.min(maxRows, Math.floor((area.h - headerH - footerH - 24 + gap) / (cardH + gap))))
  let layout = packRows(sizes, comfortable)
  if (layout.rows.length > rowLimit && comfortable < available) layout = packRows(sizes, available)
  const { rows, cards } = layout, pages = []
  rows.forEach((row, r) => {
    const page = pages[Math.floor(r / rowLimit)] ||= { rows: [], width: 0 }
    page.rows.push(row)
    page.width = Math.max(page.width, row.width + padding * 2)
  })
  pages.forEach((page, p) => {
    if (persistent) page.width = Math.max(page.width, Math.min(320, available))
    page.height = page.rows.length * (cardH + gap) - gap + headerH + footerH
    page.rows.forEach((row, r) => row.items.forEach(index => {
      const card = cards[index]
      card.page = p
      card.x = (page.width - row.width) / 2 + card.offset
      card.y = headerH + r * (cardH + gap)
      // Horizontal centre relative to the page, comparable across rows.
      card.center = card.x + card.width / 2 - page.width / 2
    }))
  })
  return { rows, cards, pages, cardH }
}

// Snapshots arrive at full window resolution. Resample once to just cover the
// card, so the canvas does not shrink a multi-megapixel image on every draw.
function shrink(image, width) {
  const { w, h } = image.size
  const scale = Math.min(1, Math.max(width / w, previewH / h))
  if (scale < 1) image.size = new HSSize(Math.ceil(w * scale), Math.ceil(h * scale))
  return image
}

function start(desktop, focused, select) {
  const held = new Set(), previews = new Map()
  let session
  function cancel() {
    if (!session) return
    session.layer?.destroy()
    session.release?.stop()
    session.redraw?.stop()
    session = undefined
  }
  function finish() {
    const item = session?.entries[session.index]
    cancel()
    if (item) hs.timer.doAfter(0, () => select(item))
  }
  function icon(s, item) {
    if (!s.icons.has(item)) s.icons.set(item, item.bundle && HSImage.fromAppBundle(item.bundle))
    return s.icons.get(item)
  }
  function capture(s, item, width) {
    if (!s.capture || s.requested.has(item)) return
    s.requested.add(item)
    item.window.snapshot().then(image => {
      if (session !== s) return
      previews.delete(item)
      previews.set(item, shrink(image, width))
      if (previews.size > cacheLimit) previews.delete(previews.keys().next().value)
      s.redraw ||= hs.timer.doAfter(0.12, () => { s.redraw = null; draw(s) })
    }).catch(() => {}) // Protected windows keep their icon or last preview.
  }
  function draw(s) {
    if (session !== s) return
    const { area, entries, layout, index, all, digits } = s, { cardH } = layout
    const page = layout.pages[layout.cards[index].page], w = page.width, h = page.height
    const invalid = digits && !entries[Number(digits) - 1]
    const name = desktop.active.space.name
    const heading = all ? 'All workspaces' : w < 240 ? name : 'Workspace ' + name
    const hint = invalid ? `No window ${digits}` : digits ? `Go to: ${digits}`
      : s.persistent ? 'hjkl / Tab · number · Enter to select · q / Esc to cancel'
      : w < 240 ? 'hjkl · Tab · Esc' : 'Tab or H J K L · number · Esc'
    const elements = [box(0, 0, w, h),
      text(heading, padding, 4, w - padding * 2, headerH - 8, 12, undefined, 'left'),
      text(`${index + 1} / ${entries.length}`, padding, 4, w - padding * 2, headerH - 8, 11, { white: 0.65 }, 'right'),
      text(hint, padding, h - footerH + 2, w - padding * 2, footerH - 4, 10, { white: 0.6 })]
    for (const row of page.rows) for (const n of row.items) {
      const item = entries[n], { x, y, width } = layout.cards[n], selected = !invalid && n === index
      const frame = { x, y, w: width, h: cardH }, preview = previews.get(item), appIcon = icon(s, item)
      elements.push(box(x, y, width, cardH, { white: selected ? 0.22 : 0.13 }, radius))
      if (preview) {
        // Fill the preview area edge to edge: keep the window's top edge,
        // crop the overflow and clip the image to the card's corners.
        const size = preview.size, scale = Math.max(width / size.w, previewH / size.h)
        elements.push({ type: 'rectangle', action: 'clip', roundedRectRadii: radius, frame },
          { type: 'rectangle', action: 'clip', frame: { x, y, w: width, h: previewH } },
          { type: 'image', image: preview, imageScaling: 'scaleToFit',
            frame: { x: x + (width - size.w * scale) / 2, y, w: size.w * scale, h: size.h * scale } },
          { type: 'resetClip' })
      } else if (appIcon) {
        elements.push({ type: 'image', image: appIcon, frame: { x: x + (width - 48) / 2, y: y + (previewH - 48) / 2, w: 48, h: 48 } })
      }
      if (appIcon) elements.push({ type: 'image', image: appIcon, frame: { x: x + 7, y: y + previewH + 8, w: 22, h: 22 } })
      elements.push(text(item.appName || 'Window', x + 35, y + previewH + 3, width - 42, 17, 11, undefined, 'left'),
        text(item.window.title || 'Untitled', x + 35, y + previewH + 19, width - 42, 16, 10, { white: 0.65 }, 'left'))
      if (all) elements.push(text(`Workspace ${item.workspace?.name || '-'}`, x + 7, y + previewH + 35, width - 14, 16, 10, blue, 'left'))
      elements.push(box(x + 5, y + 5, 22, 18, { white: 0, alpha: 0.6 }, 5),
        text(n + 1, x + 5, y + 6, 22, 16, 11),
        // Outline last so the preview never covers the selection highlight.
        { type: 'rectangle', action: 'stroke', roundedRectRadii: radius, frame,
          strokeColor: selected ? blue : { white: 0.25 }, strokeWidth: selected ? 2 : 1 })
      capture(s, item, width)
    }
    const position = center(area, w, h)
    s.layer ||= canvas(position)
    s.layer.setFrame(position).replaceElements(elements).show()
  }
  function open(all, backwards, persistent = false) {
    const current = desktop.active.space, spaces = [current]
    if (all) for (const name of workspaces.names) if (name !== current.name) spaces.push(desktop.spaces[name])
    const entries = spaces.flatMap(space => space.recent.filter(item => !item.inactive))
    if (!entries.length) return
    const area = desktop.active.area
    const sizes = entries.map(item => { try { return item.window.frame } catch { return { w: 0, h: 0 } } })
    const index = backwards ? entries.length - 1 : entries[0] === focused() ? 1 % entries.length : 0
    const s = session = { entries, area, all, index, persistent, layout: arrange(sizes, area, all, persistent), digits: '',
      requested: new Set(), icons: new Map(), capture: hs.permissions.checkScreenRecording() }
    if (!persistent) s.release = hs.timer.doEvery(0.02, () => {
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
        // Pick the card in the next row whose centre is closest to this one.
        const { rows, cards } = s.layout, current = cards[s.index]
        const row = rows[(current.row + (key === 'j' ? 1 : -1) + rows.length) % rows.length]
        s.index = row.items.reduce((best, i) =>
          Math.abs(cards[i].center - current.center) < Math.abs(cards[best].center - current.center) ? i : best)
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
      if (session && !session.persistent && !e.flags.includes('cmd')) finish()
      return false
    }
    if (type !== 'keyDown') {
      if (!session?.persistent) cancel()
      return false
    }
    const flags = e.flags, ctrl = flags.includes('ctrl'), shift = flags.includes('shift')
    const key = hs.keycodes.names[e.keyCode], digit = /^\d$/.test(key)
    if (held.has(e.keyCode) && (digit || !session)) return true
    const navigate = ['tab', 'h', 'j', 'k', 'l', 'delete'].includes(key) || digit && !shift
    if (session && key === 'escape') { cancel(); held.add(e.keyCode); return true }
    if (session?.persistent) {
      held.add(e.keyCode)
      if (flags.includes('cmd') || flags.includes('alt') || ctrl) return true
      if (key === 'q') cancel()
      else if (key === 'return' || key === 'padenter') {
        if (!session.digits || session.entries[Number(session.digits) - 1]) finish()
      } else if (navigate) move(key, shift)
      return true
    }
    if (!flags.includes('cmd') || flags.includes('alt') || (ctrl && session && !session.all) ||
        (session ? !navigate : key !== 'tab')) {
      cancel()
      return false
    }
    held.add(e.keyCode)
    if (session) move(key, shift)
    else open(ctrl, shift)
    return true
  })
  return { open: all => open(all, false, true), active: () => !!session, cancel, stop() { cancel(); unwatch(tap) } }
}
module.exports = { start }
