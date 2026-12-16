const Workspace = require('./workspace')
const { workspaces, displays, rules } = require('./config')

class Desktop {
  constructor(saved) {
    this.spaces = {}
    this.displays = []
    for (const name of workspaces.names) {
      if (this.spaces[name]) throw new Error(`Duplicate workspace ${name}`)
      this.spaces[name] = new Workspace(name, saved.workspaces?.[name])
    }
    for (const rule of rules) {
      if (rule.workspace && !this.spaces[rule.workspace]) throw new Error(`Unknown workspace ${rule.workspace}`)
    }
    for (const [id, record] of Object.entries(saved.displays || {})) {
      const space = this.spaces[record.workspace]
      if (!space || this.displayFor(space)) continue
      const display = { id, space, previous: this.spaces[record.previous] }
      this.displays.push(display)
      if (record.active) this.active = display
    }
  }

  windows(all) {
    const current = this.active.space, spaces = [current]
    if (all) for (const name of workspaces.names) if (name !== current.name) spaces.push(this.spaces[name])
    return spaces.flatMap(space => space.recent.filter(item => !item.inactive))
  }

  displayFor(space) { return this.displays.find(d => d.space === space) }

  update(screens, main) {
    const connected = new Map(screens.map(d => [d.id, d]))
    for (const [alias, id] of Object.entries(displays)) {
      if (connected.has(id)) connected.get(id).alias = alias
    }
    // Pins only reserve a workspace while its monitor is connected.
    const pins = new Map(), first = new Map(), shared = []
    for (const name of workspaces.names) {
      const owner = connected.get(displays[workspaces.overrides[name]?.display])
      const space = this.spaces[name]
      if (owner) {
        pins.set(space, owner)
        if (!first.has(owner)) first.set(owner, space)
      } else shared.push(space)
    }
    screens.sort((a, b) => a.area.x - b.area.x || a.area.y - b.area.y)
    let active
    for (const old of this.displays) {
      const display = connected.get(old.id)
      if (display) display.previous = old.previous
      const owner = pins.get(old.space) || display
      if (owner && (!owner.space || old === this.active)) {
        owner.space = old.space
        if (old === this.active) active = owner
      }
    }
    let spare = shared.length - screens.length + first.size
    if (spare < 0) throw new Error('Not enough unpinned workspaces')
    for (const d of screens) {
      if (first.has(d) && !pins.has(d.space)) {
        if (d.space && spare > 0) spare--
        else d.space = first.get(d)
      }
    }
    const free = shared.filter(space => !screens.some(d => d.space === space))
    for (const d of screens) {
      d.space ||= free.shift()
      if (d.previous === d.space) d.previous = undefined
    }
    this.displays = screens
    this.pins = pins
    this.active = active || connected.get(main) || screens[0]
  }

  show(space) {
    const d = this.displayFor(space) || this.pins.get(space) || this.active
    if (d.space !== space) {
      d.previous = d.space
      d.space = space
    }
    this.active = d
  }

  adjacent(step) {
    const n = this.displays.length
    return this.displays[(this.displays.indexOf(this.active) + step + n) % n]
  }

  swapAdjacent(step) {
    const a = this.active, b = this.adjacent(step)
    if (a === b || this.pins.has(a.space) || this.pins.has(b.space)) return false
    a.previous = a.space
    b.previous = b.space
    a.space = b.previous
    b.space = a.previous
    this.active = b
    return true
  }

  capture(windows) {
    const saved = { displays: {}, workspaces: {}, windows: {} }
    for (const d of this.displays) {
      saved.displays[d.id] = { workspace: d.space.name, previous: d.previous?.name, active: d === this.active }
    }
    for (const space of Object.values(this.spaces)) {
      if (space.bsp) saved.workspaces[space.name] = { mode: space.mode, tree: space.bsp.capture() }
    }
    for (const item of windows.values()) {
      const { id, pid, bundle, workspace, column, floating, summoned, popupSize, floatFrame, floatArea, rule } = item
      saved.windows[id] = { id, pid, bundle, workspace: workspace?.name, rank: workspace?.recent.indexOf(item),
        column: workspace?.columns.indexOf(column), row: column?.indexOf(item), width: column?.width,
        floating, summoned, popupSize, floatFrame, floatArea, ruleWorkspace: rule.workspace, ruleFloating: rule.floating }
    }
    return saved
  }
}

module.exports = Desktop
