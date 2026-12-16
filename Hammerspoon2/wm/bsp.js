const { layout } = require('./config')

function leaf(item) {
  return item.leaf = { item }
}

function split(first, second, axis, ratio = layout.bsp.ratio) {
  const node = { first, second, axis, ratio }
  first.parent = second.parent = node
  return node
}

function live(node) {
  return node.item ? !node.item.inactive : node.first && (live(node.first) || live(node.second))
}

function sibling(node) {
  return node.parent.first === node ? node.parent.second : node.parent.first
}

function visibleParent(node) {
  while (node?.parent) {
    if (live(sibling(node))) return node.parent
    node = node.parent
  }
}

// A run of splits on the same axis makes a row or column.
function group(node, axis) {
  let parent = visibleParent(node)
  while (parent && parent.axis === axis) {
    node = parent
    parent = visibleParent(node)
  }
  return node
}

function divider(item, dx, dy) {
  for (let node = item.leaf; node?.parent; node = node.parent) {
    const p = node.parent
    if (p.axis === (dx ? 'x' : 'y') && (p.first === node) === (dx + dy > 0) && live(sibling(node))) return p
  }
}

// Count a perpendicular stack as one tile. Local moves only rebalance affected groups.
function distribute(node, axis, shares) {
  if (!node.first) return { count: 1 }
  if (!live(node.first)) return distribute(node.second, axis, shares)
  if (!live(node.second)) return distribute(node.first, axis, shares)
  if (axis && node.axis !== axis) return { count: 1 }
  const counts = [node.first, node.second].map(child => {
    const part = distribute(child, axis, shares)
    return part.axis === node.axis ? part.count : 1
  })
  const count = counts[0] + counts[1]
  shares.set(node, counts[0] / count)
  return { count, axis: node.axis }
}

class Bsp {
  constructor(columns, tree) {
    this.pending = new Map()
    const restore = node => {
      if (node.id != null) {
        const slot = {}
        this.pending.set(node.id, slot)
        return slot
      }
      return split(restore(node.first), restore(node.second), node.axis, node.ratio)
    }
    function build(items) {
      if (!items.length) return
      if (items.length === 1) return leaf(items[0])
      const mid = Math.ceil(items.length / 2)
      return split(build(items.slice(0, mid)), build(items.slice(mid)))
    }
    this.root = tree ? restore(tree) : build(columns.flat())
  }

  capture() {
    function visit(node) {
      if (node?.item?.window) return { id: node.item.id }
      if (!node?.first) return
      const first = visit(node.first), second = visit(node.second)
      if (!first || !second) return first || second
      return { first, second, axis: node.axis, ratio: node.ratio }
    }
    return visit(this.root)
  }

  replace(parent, old, node) {
    if (!parent) this.root = node
    else if (parent.first === old) parent.first = node
    else parent.second = node
    if (node) node.parent = parent
  }

  add(item, anchor, restoring) {
    const slot = this.pending.get(item.id)
    this.pending.delete(item.id)
    if (restoring && slot) {
      slot.item = item
      item.leaf = slot
      return
    }
    const target = anchor?.leaf || this.root
    if (target) this.replace(target.parent, target, split(target, leaf(item)))
    else this.root = leaf(item)
  }

  remove(item) {
    const node = item.leaf
    item.leaf = undefined
    if (!node.parent) { this.root = undefined; return }
    const remaining = sibling(node)
    this.replace(node.parent.parent, node.parent, remaining)
    return remaining
  }

  frames(area, shares) {
    const frames = new Map()
    function visit(node, frame) {
      if (node.item && !node.item.inactive) frames.set(node.item, frame)
      if (!node.first) return
      if (!live(node.first)) return visit(node.second, frame)
      if (!live(node.second)) return visit(node.first, frame)
      // Resolve new axes once so moving a workspace won't rotate its splits.
      node.axis ||= frame.w >= frame.h ? 'x' : 'y'
      const pos = node.axis, size = pos === 'x' ? 'w' : 'h'
      const gap = Math.min(layout.gap, Math.max(0, frame[size] - 2))
      const span = frame[size] - gap
      const clamp = n => Math.max(1, Math.min(span - 1, n))
      if (shares?.has(node) && span >= 2) {
        node.ratio = clamp(Math.round((frame[size] + gap) * shares.get(node)) - gap) / span
      }
      const first = clamp(Math.floor(span * node.ratio + 1e-9))
      const second = Math.max(1, span - first)
      visit(node.first, { ...frame, [size]: first })
      visit(node.second, { ...frame, [pos]: frame[pos] + frame[size] - second, [size]: second })
    }
    if (this.root) visit(this.root, area)
    return frames
  }

  neighbor(item, dx, dy, area) {
    const frames = this.frames(area), f = frames.get(item)
    const [p, s, c, l] = dx ? ['x', 'w', 'y', 'h'] : ['y', 'h', 'x', 'w']
    const candidates = []
    for (const [other, g] of frames) {
      const gap = dx + dy > 0 ? g[p] - f[p] - f[s] : f[p] - g[p] - g[s]
      if (gap < 0 || g[c] >= f[c] + f[l] || f[c] >= g[c] + g[l]) continue
      const offset = Math.abs(g[c] + g[l] / 2 - f[c] - f[l] / 2)
      candidates.push({ other, gap, offset, start: g[c] })
    }
    candidates.sort((a, b) => a.gap - b.gap || a.offset - b.offset || a.start - b.start)
    return candidates[0]?.other
  }

  balance(area) {
    if (!this.root) return
    this.frames(area)
    const shares = new Map()
    distribute(this.root, null, shares)
    this.frames(area, shares)
  }

  relocate(item, target, axis, before, area) {
    const source = visibleParent(item.leaf), old = item.leaf.parent
    const remaining = this.remove(item)
    if (target === old) target = remaining
    const parent = target.parent
    const added = before ? split(leaf(item), target, axis) : split(target, leaf(item), axis)
    this.replace(parent, target, added)
    const shares = new Map()
    if (live(remaining)) distribute(group(remaining, source.axis), source.axis, shares)
    distribute(group(added, axis), axis, shares)
    this.frames(area, shares)
  }

  join(item, dx, dy, area) {
    const other = this.neighbor(item, dx, dy, area)
    const axis = dx ? 'y' : 'x'
    if (other) this.relocate(item, group(other.leaf, axis), axis, false, area)
  }

  move(item, dx, dy, area) {
    const other = this.neighbor(item, dx, dy, area)
    const axis = dx ? 'x' : 'y', cross = dx ? 'y' : 'x', before = dx + dy < 0
    const row = group(item.leaf, axis)
    if (other && row === group(other.leaf, axis)) {
      const old = item.leaf
      item.leaf = other.leaf
      other.leaf = old
      item.leaf.item = item
      old.item = other
    } else if (other && group(other.leaf, axis) !== group(divider(item, dx, dy), axis)) {
      this.relocate(item, other.leaf, cross, before, area)
    } else {
      const stack = group(row, cross)
      if (stack !== row) this.relocate(item, stack, axis, before, area)
    }
  }

  canExtract(item, dx, dy) {
    if (!visibleParent(item.leaf)) return false
    return this.root.axis !== (dx ? 'x' : 'y') || (dx + dy < 0 ? this.root.first : this.root.second) !== item.leaf
  }

  extract(item, dx, dy) {
    if (!this.canExtract(item, dx, dy)) return
    const axis = dx ? 'x' : 'y', before = dx + dy < 0
    this.remove(item)
    this.root = before ? split(leaf(item), this.root, axis) : split(this.root, leaf(item), axis)
  }

  rotate(item) {
    const node = visibleParent(item.leaf)
    if (node) node.axis = node.axis === 'x' ? 'y' : 'x'
  }

  resize(item, dx, dy, step, original) {
    const node = divider(item, dx, dy)
    if (!node) return
    if (!original.has(node)) original.set(node, node.ratio)
    const { minRatio, maxRatio } = layout.bsp
    node.ratio = Math.max(minRatio, Math.min(maxRatio, node.ratio + (dx + dy) * step))
  }
}

module.exports = Bsp
