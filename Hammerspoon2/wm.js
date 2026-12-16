const Desktop = require('./wm/desktop')
const placement = require('./wm/placement')
const { rules } = require('./wm/config')
const { watch, unwatch, presses, debounce } = require('./input')
const { notice } = require('./overlay')
const rex = require('./rex')

function matchRules(win) {
  const app = win.application, result = { floating: false, matches: [] }
  rules.forEach((rule, i) => {
    if (rule.bundle && rule.bundle !== app.bundleID || rule.app && rule.app !== app.name ||
        rule.title && !rule.title.test(win.title || '')) return
    result.matches.push(i + 1)
    if (rule.workspace) result.workspace = rule.workspace
    if (rule.floating != null) result.floating = rule.floating
  })
  return result
}

function start() {
  const key = 'localWM.layout'
  const saved = JSON.parse(hs.userdefaults.get(key) || '{}')
  const desktop = new Desktop(saved), windows = new Map()
  const current = () => desktop.active.space
  const save = () => hs.userdefaults.set(key, JSON.stringify(desktop.capture(windows)))
  const checkpoint = debounce(0.1, save), refresh = debounce(0.02, () => reconcile())
  const menu = hs.menubar.create()
  let activation, resolving, debugging = false, controls, picker

  function focused() {
    const item = windows.get(hs.window.focusedWindow()?.id)
    return item?.inactive ? undefined : item
  }

  function cancelActivation() {
    if (!activation) return
    unwatch(activation.input)
    activation.timer?.stop()
    activation = undefined
  }

  // A selection may trigger a delayed same-app fallback. Correct it once,
  // but never override a subsequent key press, click or unrelated activation.
  function expectFocus(target, raised) {
    const request = { target, raised }
    request.input = watch(presses, () => { cancelActivation(); refresh() }, true)
    activation = request
    function check(final) {
      if (activation !== request) return
      const actual = focused()
      if (windows.get(target.id) !== target || current().latest() !== target) return cancelActivation()
      if (!request.corrected && actual !== target && actual?.pid === target.pid) {
        request.corrected = true
        target.window.becomeMain()
        target.window.raise()
      } else if (final) {
        cancelActivation()
        if (actual !== target) refresh()
        return
      }
      request.timer = hs.timer.doAfter(final ? 0.1 : 0.2, () => check(true))
    }
    request.timer = hs.timer.doAfter(0.1, () => check(false))
  }

  function render(selecting = false) {
    const raised = placement.apply(desktop, windows, render)
    const target = current().latest()
    controls?.refresh()
    checkpoint()
    if (debugging) console.log(`${desktop.active.name}:${current().name} focus=${target?.id} columns=${current().columns.length}`)
    menu.title = desktop.displays.map(d => `${d.space.mode === 'bsp' ? '◫' : '▥'} ${d.space.name}`).join('  |  ')
    menu.setTooltip(desktop.displays.map(d => `${d.name}: ${d.space.mode} · ${d.space.name}`).join('\n'))
    if (activation) for (const item of raised) activation.raised.add(item)
    else if (!selecting && raised.size && target) expectFocus(target, raised)
    return raised
  }

  function select(item) {
    if (item && (item.inactive || !item.workspace || windows.get(item.id) !== item)) return
    cancelActivation()
    if (item) {
      desktop.show(item.workspace)
      item.workspace.select(item)
    }
    const raised = render(true)
    if (!item) {
      // Don't leave typing directed at a parked window on an empty workspace.
      hs.application.fromPID(hs.appinfo.pid)?.activate(false)
      return
    }
    const actual = focused()
    if (actual === item && !raised.size) return
    expectFocus(item, raised)
    if (actual !== item) {
      item.window.becomeMain()
      if (actual?.pid !== item.pid) item.window.application?.setFrontmost(false)
      if (!raised.has(item)) item.window.raise()
    }
  }

  function track(win, summoned = false) {
    const app = win.application, id = win.id, original = win.frame?.toJSON()
    if (!original || !app || !id || !win.isStandard || app.pid === hs.appinfo.pid) return
    if (resolving && !summoned && app.bundleID === rex.appID) return
    const rule = matchRules(win), screen = win.screen
    const item = { id, pid: app.pid, bundle: app.bundleID, appName: app.name, original, originalScreen: screen?.uuid,
      window: win, rule, floating: summoned || rule.floating }
    windows.set(id, item)
    if (summoned) return item
    const record = saved.windows?.[id]
    if (record && record.pid === app.pid && record.bundle === app.bundleID) {
      if (record.summoned && rex.restore(win, record)) {
        item.summoned = record.summoned
        item.popupSize = record.popupSize
        item.floating = true
        if (!record.workspace) return item
      }
      if (desktop.spaces[record.workspace] && record.summoned === item.summoned &&
          record.ruleWorkspace === rule.workspace && record.ruleFloating === rule.floating) {
        desktop.spaces[record.workspace].restore(item, saved.windows)
        return item
      }
    }
    if (item.floating && screen) {
      item.floatFrame = original
      item.floatArea = screen.frame.toJSON()
    }
    const space = desktop.spaces[rule.workspace] || desktop.displays.find(d => d.id === screen?.uuid)?.space || current()
    space.add(item)
    return item
  }

  function titleChanged(item) {
    if (!item.workspace || item.summoned) return false
    const old = item.rule, rule = item.rule = matchRules(item.window)
    let space = item.workspace
    if (rule.workspace && rule.workspace !== old.workspace) space = desktop.spaces[rule.workspace]
    if (rule.floating !== old.floating) item.floating = rule.floating
    if (space === item.workspace && item.floating === !item.column) return false
    item.zoom = false
    space.add(item, focused() === item)
    return true
  }

  function drop(item) {
    placement.invalidate(item)
    item.workspace?.remove(item)
    windows.delete(item.id)
    if (saved.windows) delete saved.windows[item.id]
  }

  const titles = new Set()
  function reconcile(force = false) {
    const before = current().latest(), seen = new Set()
    let changed = force
    const spaces = hs.screen.spacesAvailable()
    for (const win of hs.window.allWindows()) {
      if (!win.isStandard || !win.id) continue
      seen.add(win.id)
      let item = windows.get(win.id)
      if (item && item.pid !== win.pid) { drop(item); item = undefined }
      if (!item) {
        item = track(win)
        if (!item) continue
        changed = true
      }
      item.window = win
      const reason = win.application?.isHidden ? 'hidden' : win.isMinimized ? 'minimized' : win.isFullscreen ? 'fullscreen'
        : spaces && !win.spaces.some(s => s.isCurrent) ? 'space' : undefined
      if (item.inactive !== reason) {
        item.inactive = reason
        placement.invalidate(item)
        changed = true
      }
      if (titles.has(item.id) && titleChanged(item)) changed = true
    }
    titles.clear()
    for (const item of windows.values()) {
      if (!seen.has(item.id) && !hs.window.forID(item.id)) { drop(item); changed = true }
    }
    const item = focused()
    if (activation && (current().latest() !== activation.target || !activation.input.isEnabled() ||
        item && item.pid !== activation.target.pid && !activation.raised.has(item))) cancelActivation()
    if (before && !windows.has(before.id) && current().latest()) return select(current().latest())
    if (!activation && item && item !== current().latest()) {
      if (!item.workspace) current().add(item, true)
      desktop.show(item.workspace)
      item.workspace.select(item)
      changed = true
    }
    if (changed) render()
  }

  function screens() {
    const displays = hs.screen.all().map(s => ({ id: s.uuid, name: s.name, area: s.frame.toJSON(), full: s.fullFrame.toJSON() }))
    if (!displays.length) {
      if (!desktop.active) throw new Error('No displays available')
      return
    }
    cancelActivation()
    picker?.cancel()
    controls?.hide()
    desktop.update(displays, hs.screen.main()?.uuid)
    for (const item of windows.values()) placement.invalidate(item)
    reconcile(true)
  }

  function park(item) {
    const space = item.workspace
    if (!space) return
    const restore = focused() === item && space === current()
    space.remove(item)
    if (restore) select(space.latest())
    else render()
  }

  let queue = Promise.resolve()
  const pending = new Set()
  function enqueue(fn) {
    const job = queue.then(fn)
    queue = job.catch(() => {})
    return job
  }

  async function summon(target, popup) {
    if (pending.has(target)) throw new Error('Rex summon already in progress')
    const origin = focused(), space = current()
    pending.add(target)
    try {
      return await enqueue(async () => {
        if (current() !== space || focused() !== origin) return
        let interrupted = false
        const guard = watch(presses, () => { interrupted = true }, true)
        const uninterrupted = () => !interrupted && current() === space && guard.isEnabled()
        resolving = true
        try {
          const floats = new Map([...windows.values()].filter(i => i.floating && !i.inactive).map(i => [i.id, i.pid]))
          const { win, configure } = await rex.resolve(target, uninterrupted, floats, popup)
          if (!uninterrupted()) return
          let item = windows.get(win.id)
          if (item && item === origin && !popup) return park(item)
          if (!item && configure) item = track(win, true)
          if (!item?.floating || item.pid !== win.pid) throw new Error('Rex float unavailable')
          item.summoned = target
          item.popupSize = popup ? { w: 710, h: 200 } : undefined
          item.zoom = false
          space.add(item, true)
          select(item)
          async function ensureFocus() {
            const deadline = Date.now() + 1000
            while (uninterrupted() && item.workspace === current()) {
              if (focused() === item) return true
              if (Date.now() >= deadline) throw new Error('Cannot focus Rex float')
              await new Promise(resolve => hs.timer.doAfter(0.02, resolve))
            }
            return false
          }
          if (!await ensureFocus()) return
          if (configure) {
            await configure(ensureFocus)
            if (item.placement?.area && item.workspace === space && item.summoned === target) placement.verify(item)
          }
          return win
        } finally {
          resolving = false
          unwatch(guard)
          refresh()
        }
      })
    } finally { pending.delete(target) }
  }

  function inspect() {
    const w = hs.window.focusedWindow()
    if (!w?.application) return null
    const item = windows.get(w.id)
    return { id: w.id, app: w.application.name, bundle: w.application.bundleID, title: w.title,
      rules: matchRules(w), managed: !!item, workspace: item?.workspace?.name, floating: item?.floating, frame: w.frame }
  }

  function status() {
    const workspaces = {}, inactive = {}, parked = []
    for (const s of Object.values(desktop.spaces)) {
      if (!s.recent.length && !desktop.displayFor(s)) continue
      workspaces[s.name] = { mode: s.mode, bsp: s.bsp?.capture(), tile: s.latest(false)?.id,
        recent: s.recent.map(i => i.id), floats: s.recent.filter(i => i.floating).map(i => i.id),
        columns: s.columns.map(c => ({ width: c.width, rows: c.map(i => i.id) })) }
    }
    for (const i of windows.values()) {
      if (i.inactive) inactive[i.id] = i.inactive
      if (i.placement && !i.placement.target.w) parked.push(i.id)
    }
    const displays = desktop.displays.map(d => ({ id: d.id, name: d.name, alias: d.alias, area: d.area,
      workspace: d.space.name, previous: d.previous?.name }))
    return { active: current().name, focused: focused()?.id, debug: debugging, displays, workspaces, inactive, parked }
  }

  const filter = hs.windowfilter.create(win => win.isStandard)
  if (!filter) throw new Error('Cannot create window filter')
  const events = ['windowCreated', 'windowDestroyed', 'windowFocused', 'windowUnfocused', 'windowMoved',
    'windowTitleChanged', 'windowMinimized', 'windowUnminimized', 'windowHidden', 'windowUnhidden',
    'windowFullscreened', 'windowUnfullscreened', 'windowAllowed', 'windowRejected']
  function change(win, app, event) {
    if (win && event === 'windowMoved') {
      const item = windows.get(win.id)
      if (item && !item.inactive && !item.window.isFullscreen) {
        if (placement.moved(item)) checkpoint()
        return
      }
    }
    if (win && event === 'windowTitleChanged') titles.add(win.id)
    refresh()
  }
  function stop() {
    filter.pause()
    hs.screen.off('change', screens)
    hs.screen.off('spaceChange', refresh)
    hs.power.off('systemDidWake', screens)
    hs.power.off('screensDidWake', screens)
    cancelActivation()
    picker?.stop()
    controls?.stop()
    menu.destroy()
    try { if (desktop.active) save() } finally {
      for (const item of windows.values()) {
        try { placement.release(item) } catch (error) { console.warn(String(error)) }
      }
    }
  }
  try {
    for (const event of events) filter.on(event, change)
    hs.screen.on('change', screens)
    hs.screen.on('spaceChange', refresh)
    hs.power.on('systemDidWake', screens)
    hs.power.on('screensDidWake', screens)
    screens()
    controls = require('./wm/controls').start(desktop, select, render, inspect)
    try { picker = require('./wm/picker').start(desktop, focused, select) }
    catch (error) { console.error(String(error)); notice('Window picker unavailable') }
  } catch (error) { stop(); throw error }
  return { inspect, status, reconcile: screens, debug: enabled => debugging = !!enabled, summon, stop,
    parkPopup: (win, valid) => enqueue(() => {
      const item = windows.get(win.id)
      if (item?.floating && valid()) park(item)
    }) }
}

module.exports = { start }
