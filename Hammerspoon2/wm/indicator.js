function snapshot(canvas) {
  try {
    const image = canvas.imageFromCanvas()
    if (!image) throw new Error('Could not render workspace indicator')
    return image
  } finally {
    canvas.destroy()
  }
}

function layoutIcon(mode) {
  const canvas = hs.canvas.create({ x: 0, y: 0, w: 22, h: 16 })
  // Clip the next scrolling column at the right edge of the 22-point icon.
  const rectangles = mode === 'bsp'
    ? [[1.5, 1.5, 8, 13], [12.5, 1.5, 8, 5], [12.5, 8.5, 8, 5]]
    : [[0.5, 1.5, 15, 13], [18.5, 1.5, 15, 13]]
  canvas.appendElements(rectangles.map(([x, y, w, h]) => ({
    type: 'rectangle', action: 'stroke', strokeColor: { white: 1 }, strokeWidth: 1,
    roundedRectRadii: 0.8, frame: { x, y, w, h },
  })))
  return snapshot(canvas)
}

function create() {
  const icons = { scrolling: layoutIcon('scrolling'), bsp: layoutIcon('bsp') }
  const menu = hs.menubar.create()
  let previous, redraw

  function update(displays) {
    const tooltip = displays.map(d => `${d.name}: ${d.space.mode} · ${d.space.name}`).join('\n')
    if (tooltip === previous) return
    const canvas = hs.canvas.create({ x: 0, y: 0, w: 1, h: 18 })
    const elements = []
    let x = 0
    function label(text, textSize) {
      const size = canvas.minimumTextSize({ textSize }, text)
      const w = Math.ceil(size.w)
      elements.push({ type: 'text', text, textSize, textColor: { white: 1 },
        frame: { x, y: (18 - size.h) / 2, w, h: size.h } })
      x += w
    }
    for (const { space } of displays) {
      if (x) {
        x += 7
        label('|', 13)
        x += 7
      }
      elements.push({ type: 'image', image: icons[space.mode], frame: { x, y: 1, w: 22, h: 16 } })
      x += 26
      label(space.name, 10)
    }
    canvas.setSize({ w: x, h: 18 }).appendElements(elements)
    const image = snapshot(canvas)
    image.template = true
    menu.setIcon(image)
    menu.setTooltip(tooltip)
    previous = tooltip
  }

  // macOS can rebuild the menu bar just after a display change or wake.
  function refresh(displays) {
    redraw?.stop()
    redraw = hs.timer.doAfter(0.3, () => {
      previous = undefined
      update(displays)
    })
  }

  return { update, refresh, destroy() { redraw?.stop(); menu.destroy() } }
}

module.exports = { create }
