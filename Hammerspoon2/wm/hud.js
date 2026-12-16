const { canvas, box, text, center, blue } = require('../overlay')

// Keys and labels come from the same rows used for dispatch.
function menu(display, title, prefix, groups, footer = []) {
  const { area, space } = display
  const cols = groups.length, rows = Math.max(...groups.map(group => group.rows.length))
  const w = Math.min(area.w - 24, cols === 1 ? 412 : 686)
  const h = 142 + 31 * rows, frame = center(area, w, h)
  frame.y = area.y + area.h - h - 22
  const muted = '#abb3c4', dim = '#737b8c', accent = '#a8cbff'
  const elements = [box(0, 0, w, h, '#414652', 16), box(1, 1, w - 2, h - 2, '#171920', 15)]
  function label(value, x, y, width, size, color, align = 'left') {
    elements.push(text(value, x, y, width, size + 7, size, color, align))
  }
  const badge = prefix.length * 8 + 20
  elements.push(box(21, 16, badge, 26, '#34445d', 6))
  label(prefix, 21, 20, badge, 13, accent, 'center')
  label(title, badge + 32, 19, w - badge - 225, 15)
  const status = space ? `Workspace ${space.name} · ${space.mode === 'bsp' ? 'BSP' : 'Scrolling'}` : 'Normal'
  label(status, w - 202, 20, 180, 12, muted, 'right')
  const colW = (w - 42) / cols
  groups.forEach((group, col) => {
    const x = 21 + col * colW
    label(group.title.toUpperCase(), x, 56, colW, 11, blue)
    group.rows.forEach(({ key, label: name, enabled = true, active }, i) => {
      const y = 81 + 31 * i, cap = key === 'tab' ? 'Tab' : key, width = Math.max(26, cap.length * 8 + 14)
      elements.push(box(x, y, width, 23, enabled ? '#303540' : '#22252d', 5))
      label(cap, x, y + 3, width, 12, enabled ? '#dee6f8' : dim, 'center')
      label(name + (active ? '  ✓' : ''), x + width + 9, y + 3, colW - width - 12, 13,
        active ? '#91d4ae' : enabled ? undefined : dim)
    })
  })
  elements.push(box(21, h - 48, w - 42, 1, '#343943', 0))
  footer.forEach(({ key, label: name }, i) => {
    const x = 21 + i * w / 5
    label(key, x, h - 34, 18, 13, accent)
    label(name, x + 20, h - 33, w / 5 - 20, 12, muted)
  })
  label('Esc  Cancel', 21, h - 33, w - 42, 12, muted, 'right')
  return canvas(frame).appendElements(elements).show()
}

module.exports = { menu }
