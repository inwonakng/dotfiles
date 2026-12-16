const { displays } = require('./config')

// No virtual workspaces. Only explicitly summoned popups enter placement.
class NormalDesktop {
  constructor(registry) {
    this.registry = registry
    this.displays = []
    this.popups = new Map()
  }

  get active() {
    const main = hs.screen.main()?.uuid
    return this.displays.find(d => d.id === main) || this.displays[0]
  }

  update(screens) {
    this.displays = screens
    for (const d of screens) d.alias = Object.keys(displays).find(name => displays[name] === d.id)
    for (const item of this.popups.values()) {
      if (item.display && !screens.some(d => d.id === item.display)) item.display = this.active.id
    }
  }

  windows() {
    return hs.window.orderedWindows().map(win => this.registry.get(win.id))
      .filter(item => item && !item.inactive && (!item.summoned || item.display))
  }

  show(item) {
    this.popups.set(item.id, item)
    item.display = this.active.id
  }
}

module.exports = NormalDesktop
