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

module.exports = { canvas, text, box, center, panel, notice, blue }
