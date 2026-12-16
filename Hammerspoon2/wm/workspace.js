const Bsp = require('./bsp')
const { layout, workspaces } = require('./config')

function remove(list, item) {
  const index = list.indexOf(item)
  if (index < 0) throw new Error('Missing workspace member')
  list.splice(index, 1)
}

function available(item) { return !item.inactive }

class Workspace {
  constructor(name, saved) {
    const options = workspaces.overrides[name] || {}
    this.name = name
    this.defaultWidth = options.width ?? layout.scrolling.width
    this.recent = []
    this.columns = []
    if (saved?.tree) this.bsp = new Bsp([], saved.tree)
    this.setMode(saved?.mode || options.layout || layout.default)
  }

  setMode(mode) {
    if (mode === 'bsp') this.bsp ||= new Bsp(this.columns)
    this.mode = mode
  }

  latest(floating) {
    return this.recent.find(item => available(item) && (floating == null || item.floating === floating))
  }

  select(item) {
    remove(this.recent, item)
    this.recent.unshift(item)
  }

  insertColumn(index, item, width = this.defaultWidth) {
    item.column = [item]
    item.column.width = width
    this.columns.splice(index, 0, item.column)
  }

  untile(item) {
    remove(item.column, item)
    if (!item.column.length) remove(this.columns, item.column)
    item.column = undefined
  }

  remove(item) {
    remove(this.recent, item)
    if (item.leaf) this.bsp.remove(item)
    if (item.column) this.untile(item)
    item.workspace = undefined
  }

  add(item, foreground = false) {
    const width = item.column?.width
    item.workspace?.remove(item)
    item.workspace = this
    if (!item.floating) {
      const anchor = this.latest(false)
      this.insertColumn(this.columns.indexOf(anchor?.column) + 1, item, width)
      this.bsp?.add(item, anchor)
    }
    if (foreground) this.recent.unshift(item)
    else this.recent.push(item)
  }

  // AX windows can arrive out of order, even after the initial scan.
  restore(item, records) {
    const record = records[item.id]
    const position = (list, key) => {
      const index = list.findIndex(member => {
        const other = records[(key === 'column' ? member[0] : member).id]
        return other?.workspace === this.name && other[key] >= record[key]
      })
      return index < 0 ? list.length : index
    }
    item.workspace = this
    item.floating = record.floating
    item.floatFrame = record.floatFrame
    item.floatArea = record.floatArea
    if (!item.floating) {
      this.bsp?.add(item, this.latest(false), true)
      const index = position(this.columns, 'column')
      const column = this.columns[index]
      if (column && records[column[0].id]?.column === record.column) {
        column.splice(position(column, 'row'), 0, item)
        item.column = column
      } else this.insertColumn(index, item, record.width)
    }
    this.recent.splice(position(this.recent, 'rank'), 0, item)
  }

  adjacent(column, dx) {
    for (let i = this.columns.indexOf(column) + dx; this.columns[i]; i += dx) {
      if (this.columns[i].some(available)) return this.columns[i]
    }
  }

  neighbor(item, dx, dy, area) {
    if (item.floating) {
      const floats = this.recent.filter(i => available(i) && i.floating).sort((a, b) => a.id - b.id)
      if (dy || floats.length === 1) return this.latest(false)
      return floats[(floats.indexOf(item) + dx + floats.length) % floats.length]
    }
    if (this.mode === 'bsp') return this.bsp.neighbor(item, dx, dy, area)
    const rows = item.column.filter(available), row = rows.indexOf(item)
    if (dy) return rows[row + dy] || this.latest(true)
    const others = this.adjacent(item.column, dx)?.filter(available)
    if (others) return others[Math.min(row, others.length - 1)]
  }

  move(item, dx, dy, area) {
    const column = item.column
    if (!column) return
    if (this.mode === 'bsp') return this.bsp.move(item, dx, dy, area)
    if (dy) {
      const other = this.neighbor(item, dx, dy, area)
      if (!other?.column) return
      const a = column.indexOf(item), b = column.indexOf(other)
      column[a] = other
      column[b] = item
    } else {
      const i = this.columns.indexOf(column)
      if (column.some(other => other !== item && other.window)) {
        this.untile(item)
        this.insertColumn(dx < 0 ? i : i + 1, item)
      } else {
        const other = this.adjacent(column, dx)
        if (!other) return
        this.columns[this.columns.indexOf(other)] = column
        this.columns[i] = other
      }
    }
  }

  join(item, dx, dy, area) {
    if (!item.column) return
    if (this.mode === 'bsp') return this.bsp.join(item, dx, dy, area)
    const column = dx && this.adjacent(item.column, dx)
    if (!column) return
    this.untile(item)
    column.push(item)
    item.column = column
  }

  frames(area) {
    const anchor = this.latest(false)
    if (!anchor) return new Map()
    if (anchor.zoom) return new Map([[anchor, area]])
    if (this.mode === 'bsp') return this.bsp.frames(area)
    const { gap } = layout, visible = [], frames = new Map()
    let x = 0, offset = 0
    for (const column of this.columns) {
      const rows = column.filter(available)
      if (!rows.length) continue
      const preferred = Math.floor(area.w * column.width), step = (area.h + gap) / rows.length
      const cells = rows.map((item, i) => {
        const y = Math.floor(i * step), height = Math.floor((i + 1) * step) - y - gap
        const fit = item.scrollFit
        if (fit && (fit.target.w !== preferred || fit.target.h !== height)) item.scrollFit = undefined
        const { w, h } = item.scrollFit?.size || { w: preferred, h: height }
        return { item, y: area.y + y + Math.floor((height - h) / 2), w, h }
      })
      const width = Math.max(...cells.map(cell => cell.w))
      if (column === anchor.column) x = area.x + Math.floor((area.w - width) / 2) - offset
      offset += width + gap
      visible.push({ cells, width })
    }
    for (const { cells, width } of visible) {
      if (x + width > area.x && x < area.x + area.w) {
        for (const { item, y, w, h } of cells) {
          let left = x + Math.floor((width - w) / 2)
          if (x < area.x) left = x + width - w
          else if (x + width > area.x + area.w) left = x
          frames.set(item, { x: left, y, w, h })
        }
      }
      x += width + gap
    }
    return frames
  }
}

module.exports = Workspace
