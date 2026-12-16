const blue = '#8ab4f8'

function canvas(frame) {
  return hs.canvas.create(frame).level('overlay').behaviorList(['canJoinAllSpaces', 'stationary']).ignoreMouseEvents(true)
}

function box(x, y, w, h, fillColor = { white: 0.1, alpha: 0.96 }, radius = 10) {
  return { type: 'rectangle', action: 'fill', fillColor, roundedRectRadii: radius, frame: { x, y, w, h } }
}

function text(value, x, y, w, h, size = 14, color = '#f4f4f4', align = 'center') {
  return { type: 'text', text: String(value), textSize: size, textColor: color, textAlignment: align,
    textLineBreak: 'truncateTail', frame: { x, y, w, h } }
}

function center(area, w, h) {
  return { x: area.x + (area.w - w) / 2, y: area.y + (area.h - h) / 2, w, h }
}

function panel(lines, area, w, bottom = false) {
  const h = 24 + lines.length * 23, frame = center(area, w, h)
  if (bottom) frame.y = area.y + area.h - h - 18
  return canvas(frame).appendElements([box(0, 0, w, h), ...lines.map((line, i) =>
    text(line, 10, 12 + 23 * i, w - 20, 23, i ? 14 : 16, i ? undefined : blue))]).show()
}

function notice(message, seconds = 1.5) {
  const lines = String(message).split('\n'), area = hs.screen.main()?.frame
  if (!area) return
  const w = Math.min(area.w, Math.max(...lines.map(s => s.length)) * 9 + 56)
  const display = panel(lines, area, w)
  hs.timer.doAfter(seconds, () => display.destroy())
}

// Pretty-print JSON, keeping small objects and arrays on one line.
function pretty(value, room = 64, indent = '') {
  const flat = JSON.stringify(value, null, 1).replace(/\n\s*/g, ' ')
  if (value === null || typeof value !== 'object' || (indent && flat.length <= room)) return flat
  const inner = indent + '  ', list = Array.isArray(value)
  const entries = list ? value.map(v => inner + pretty(v, room - 2, inner))
    : Object.entries(value).map(([k, v]) => `${inner}${JSON.stringify(k)}: ${pretty(v, room - k.length - 6, inner)}`)
  if (!entries.length) return flat
  return `${list ? '[' : '{'}\n${entries.join(',\n')}\n${indent}${list ? ']' : '}'}`
}

const mono = { textDesign: 'monospaced', textSize: 13 }
const syntax = { key: blue, string: '#a8d8a0', literal: '#f0b878', other: '#9aa0a6' }
const token = /("(?:[^"\\]|\\.)*(?:"|$))(?=\s*:)|("(?:[^"\\]|\\.)*(?:"|$))|(-?\d[\d.eE+-]*|true|false|null)|([^"\-\dtfn]+|.)/g

// A panel showing syntax-highlighted JSON between a title and a footer.
function jsonPanel(title, json, footer, area) {
  const probe = hs.canvas.create({ x: 0, y: 0, w: 10, h: 10 })
  const size = probe.minimumTextSize(mono, 'M'.repeat(40))
  probe.destroy()
  const cw = (size.w || 320) / 40, lh = Math.max(18, Math.ceil(size.h || 0) + 2), pad = 18
  let lines = json.split('\n')
  const w = Math.min(area.w * 0.9, 760, Math.max(430, Math.max(...lines.map(l => l.length)) * cw + 2 * pad))
  const cols = Math.floor((w - 2 * pad) / cw), rows = Math.floor((area.h * 0.9 - 104) / lh)
  if (lines.length > rows) lines = [...lines.slice(0, rows - 1), '…']
  lines = lines.map(l => l.length > cols ? l.slice(0, cols - 1) + '…' : l)
  const top = 47, h = top + lines.length * lh + 57
  const elements = [box(0, 0, w, h), text(title, pad, 12, w - 2 * pad, 23, 16, blue),
    box(10, top - 8, w - 20, lines.length * lh + 16, { white: 0.16, alpha: 1 }, 6)]
  lines.forEach((line, row) => {
    for (const m of line.matchAll(token)) {
      if (!m[0].trim()) continue
      const color = m[1] ? syntax.key : m[2] ? syntax.string : m[3] ? syntax.literal : syntax.other
      elements.push({ ...text(m[0], pad + m.index * cw, top + row * lh, m[0].length * cw + 4, lh, 13, color, 'left'),
        ...mono, textLineBreak: 'clip' })
    }
  })
  elements.push(text(footer, pad, h - 35, w - 2 * pad, 23, 13, syntax.other))
  return canvas(center(area, w, h)).appendElements(elements).show()
}

module.exports = { canvas, text, box, center, panel, notice, pretty, jsonPanel, blue }
