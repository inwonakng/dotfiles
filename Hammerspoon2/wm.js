const Desktop = require('./wm/desktop')
const NormalDesktop = require('./wm/normal')
const placement = require('./wm/placement')
const { rules, mode: defaultMode } = require('./wm/config')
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

function start(reload) {
  const key = 'localWM.layout', modeKey = 'localWM.mode', popupKey = 'localWM.popups'
  const override = hs.userdefaults.get(modeKey)
  const mode = override || defaultMode, tiling = mode === 'tiling'
  if (override === defaultMode) hs.userdefaults.clear(modeKey)
  function toggleMode() {
    const next = tiling ? 'normal' : 'tiling'
    if (next === defaultMode) hs.userdefaults.clear(modeKey)
    else hs.userdefaults.set(modeKey, next)
    reload()
  }

  const saved = tiling ? JSON.parse(hs.userdefaults.get(key) || '{}') : {}
  const popups = JSON.parse(hs.userdefaults.get(popupKey) || '{}')
  const windows = new Map(), missing = new Map()
  const desktop = tiling ? new Desktop(saved) : new NormalDesktop(windows)
  const managed = tiling ? windows : desktop.popups
  const current = () => desktop.active.space
  function save() {
    if (tiling) hs.userdefaults.set(key, JSON.stringify(desktop.capture(windows)))
  }
  // Carry popup ownership across a reload without modifying the saved tiled layout.
  function savePopups() {
    const records = {}
    for (const item of managed.values()) {
      if (!item.summoned) continue
      const { id, pid, summoned, popupSize } = item
      records[id] = { id, pid, summoned, popupSize, parked: tiling ? !item.workspace : !item.display }
    }
    hs.userdefaults.set(popupKey, JSON.stringify(records))
  }
  const checkpoint = debounce(0.1, save), refresh = debounce(0.02, () => reconcile())
  const indicator = tiling ? require('./wm/indicator').create() : null
  let activation, resolving, debugging = false, controls, picker

  const history = []
  function log(event, item, detail) {
    let line = new Date().toTimeString().slice(0, 8) + ' ' + event
    if (item) {
      line += ` ${item.appName}#${item.id} workspace=${item.workspace?.name ?? '-'} floating=${!!item.floating}`
      if (item.summoned) line += ' summoned=' + item.summoned
    }
    if (detail) line += ' ' + detail
    history.push(line)
    if (history.length > 300) history.shift()
  }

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
    const raised = placement.apply(desktop, managed, render)
    controls?.refresh()
    if (!tiling) return raised
    checkpoint()
    const target = current().latest()
    if (debugging) console.log(`${desktop.active.name}:${current().name} focus=${target?.id} columns=${current().columns.length}`)
    indicator.update(desktop.displays)
    if (activation) for (const item of raised) activation.raised.add(item)
    else if (!selecting && raised.size && target) expectFocus(target, raised)
    return raised
  }

  function select(item) {
    if (item && (item.inactive || (tiling && !item.workspace) || windows.get(item.id) !== item)) return
    cancelActivation()
    if (tiling && item) {
      desktop.show(item.workspace)
      item.workspace.select(item)
    }
    const raised = tiling ? render(true) : null
    if (!item) {
      // Don't leave typing directed at a parked window on an empty workspace.
      hs.application.fromPID(hs.appinfo.pid)?.activate(false)
      return
    }
    const actual = focused()
    if (actual === item && !raised?.size) return
    if (tiling) expectFocus(item, raised)
    if (actual !== item) {
      item.window.becomeMain()
      if (actual?.pid !== item.pid) item.window.application?.setFrontmost(false)
      if (!raised?.has(item)) item.window.raise()
    }
  }

  function track(win, summoned = false) {
    const app = win.application, id = win.id, original = win.frame?.toJSON()
    if (!original || !app || !id || !win.isStandard || app.pid === hs.appinfo.pid) return
    if (resolving && !summoned && app.bundleID === rex.appID) return
    const slot = missing.get(id)
    if (slot) {
      missing.delete(id)
      if (!summoned && slot.pid === app.pid && slot.bundle === app.bundleID &&
          (!slot.summoned || rex.restore(win, slot))) {
        slot.window = win
        windows.set(id, slot)
        if (!tiling) {
          desktop.popups.set(id, slot)
          if (slot.display) slot.display = win.screen?.uuid || desktop.active.id
        } else titleChanged(slot)
        return slot
      }
      slot.workspace?.remove(slot)
    }
    const rule = tiling ? matchRules(win) : {}, screen = win.screen
    const item = { id, pid: app.pid, bundle: app.bundleID, appName: app.name, original, originalScreen: screen?.uuid,
      window: win, rule, floating: summoned || rule.floating }
    windows.set(id, item)
    if (summoned) return item
    const record = saved.windows?.[id]
    const popup = popups[id] || (record?.summoned && record)
    if (popup && rex.restore(win, popup)) {
      item.summoned = popup.summoned
      item.popupSize = popup.popupSize
      item.floating = true
      if (!tiling) {
        desktop.popups.set(id, item)
        if (!popup.parked) item.display = screen?.uuid || desktop.active.id
      }
      if (popup.parked ?? !popup.workspace) return item
    } else if (popup) log('restore-missed', item, 'popup=' + popup.summoned)
    if (!tiling) return item
    if (record && record.pid === app.pid && record.bundle === app.bundleID) {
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
    const from = item.workspace.name
    space.add(item, focused() === item)
    log('reclassify', item, 'reason=title-rule from=' + from)
    return true
  }

  function drop(item, reason) {
    log('drop', item, 'reason=' + reason)
    placement.invalidate(item)
    windows.delete(item.id)
    if (!tiling) desktop.popups.delete(item.id)
    delete popups[item.id]
    if (saved.windows) delete saved.windows[item.id]
    // AX can lose windows before wake recovery starts. Keep the inactive layout
    // slot, but release the AX handle and stop polling it after the grace period.
    if (reason === 'missing' && (tiling || item.summoned)) {
      item.window = undefined
      missing.set(item.id, item)
    } else item.workspace?.remove(item)
  }

  function forgetMissing(pid) {
    for (const item of missing.values()) {
      if (item.pid !== pid) continue
      item.workspace?.remove(item)
      missing.delete(item.id)
    }
  }

  const registry = require('./wm/registry').create(windows, {
    track, drop, forgetMissing, invalidate: placement.invalidate, titleChanged, refresh, log,
  })
  const spaceChanged = () => registry.request()
  let wakeTimers = []

  function reconcile(force = false) {
    const before = current()?.latest()
    let changed = registry.sync(force, wakeTimers.length > 0) || force
    if (!tiling) {
      if (changed && managed.size) render()
      return
    }
    const item = focused()
    if (activation && (current().latest() !== activation.target || !activation.input.isEnabled() ||
        item && item.pid !== activation.target.pid && !activation.raised.has(item))) cancelActivation()
    if (before && (!windows.has(before.id) || (!wakeTimers.length && before.inactive === 'missing')) && current().latest()) {
      return select(current().latest())
    }
    if (!activation && item && item !== current().latest()) {
      if (!item.workspace) {
        current().add(item, true)
        log('unpark', item, 'reason=focus')
      }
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
    indicator?.refresh(desktop.displays)
    rescan()
  }

  function rescan() {
    for (const item of managed.values()) placement.invalidate(item)
    reconcile(true)
  }

  function cancelWake() {
    for (const timer of wakeTimers) timer.stop()
    wakeTimers = []
  }
  function wake(event) {
    cancelWake()
    log('wake ' + event)
    const delays = [1, 3, 5]
    wakeTimers = delays.map(seconds => hs.timer.doAfter(seconds, () => {
      const final = seconds === delays[delays.length - 1]
      if (final) wakeTimers = []
      log('wake rescan +' + seconds + 's')
      rescan()
      if (final) log('wake recovery complete')
    }))
    screens()
  }
  const systemWake = () => wake('systemDidWake')
  const screensWake = () => wake('screensDidWake')

  function park(item) {
    log('park', item)
    if (!tiling) {
      item.display = undefined
      render()
      if (focused() === item) select(desktop.windows()[0])
      return
    }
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
        // The edit popup already watches input so it can queue early keystrokes.
        const guard = popup ? null : watch(presses, () => { interrupted = true }, true)
        const uninterrupted = () => current() === space &&
          (popup ? popup.uninterrupted() : !interrupted && guard.isEnabled())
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
          const from = item.workspace?.name
          if (tiling) space.add(item, true)
          else { desktop.show(item); render() }
          log('summon', item, from && 'from=' + from)
          select(item)
          async function ensureFocus() {
            const deadline = Date.now() + 1000
            while (uninterrupted() && (tiling ? item.workspace === current() : item.display)) {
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
          if (popup && !uninterrupted()) return
          return win
        } finally {
          resolving = false
          unwatch(guard)
          registry.request(hs.application.matchingBundleID(rex.appID)?.pid)
        }
      })
    } finally { pending.delete(target) }
  }

  function inspect() {
    const w = hs.window.focusedWindow()
    if (!w?.application) return null
    const item = windows.get(w.id)
    return { id: w.id, app: w.application.name, bundle: w.application.bundleID, title: w.title,
      rules: tiling ? matchRules(w) : undefined, managed: managed.has(w.id),
      workspace: item?.workspace?.name, floating: item?.floating, frame: w.frame }
  }

  function status() {
    const workspaces = {}, inactive = {}, parked = []
    for (const s of Object.values(desktop.spaces || {})) {
      const recent = s.recent.filter(i => i.window)
      if (!recent.length && !desktop.displayFor(s)) continue
      workspaces[s.name] = { mode: s.mode, bsp: s.bsp?.capture(), tile: s.latest(false)?.id,
        recent: recent.map(i => i.id), floats: recent.filter(i => i.floating).map(i => i.id),
        columns: s.columns.map(c => ({ width: c.width, rows: c.filter(i => i.window).map(i => i.id) }))
          .filter(c => c.rows.length) }
    }
    for (const i of windows.values()) {
      if (i.inactive) inactive[i.id] = i.inactive
      if (i.placement && !i.placement.target.w) parked.push(i.id)
    }
    const displays = desktop.displays.map(d => ({ id: d.id, name: d.name, alias: d.alias, area: d.area,
      workspace: d.space?.name, previous: d.previous?.name }))
    return { mode, active: current()?.name, focused: focused()?.id, debug: debugging, displays, workspaces, inactive, parked }
  }

  const filter = hs.windowfilter.create(win => win.isStandard)
  if (!filter) throw new Error('Cannot create window filter')
  const events = ['windowCreated', 'windowDestroyed', 'windowFocused', 'windowUnfocused', 'windowMoved',
    'windowTitleChanged', 'windowMinimized', 'windowUnminimized', 'windowHidden', 'windowUnhidden',
    'windowFullscreened', 'windowUnfullscreened', 'windowAllowed', 'windowRejected']
  function change(win, app, event) {
    if (win && event === 'windowMoved') {
      const item = managed.get(win.id)
      if (!tiling && !item) return
      if (item && !item.inactive && !item.window.isFullscreen) {
        if (placement.moved(item)) checkpoint()
        return
      }
    }
    if (win && event === 'windowTitleChanged') registry.title(win)
    else registry.request(win?.pid)
  }
  function stop() {
    filter.pause()
    registry.stop()
    hs.screen.off('change', screens)
    hs.screen.off('spaceChange', spaceChanged)
    hs.power.off('systemDidWake', systemWake)
    hs.power.off('screensDidWake', screensWake)
    cancelWake()
    cancelActivation()
    picker?.stop()
    controls?.stop()
    indicator?.destroy()
    try {
      if (desktop.active) { save(); savePopups() }
    } finally {
      for (const item of managed.values()) {
        try { placement.release(item) } catch (error) { console.warn(String(error)) }
      }
    }
  }
  try {
    registry.start()
    for (const event of events) filter.on(event, change)
    hs.screen.on('change', screens)
    hs.screen.on('spaceChange', spaceChanged)
    hs.power.on('systemDidWake', systemWake)
    hs.power.on('screensDidWake', screensWake)
    screens()
    try { picker = require('./wm/picker').start(desktop, focused, select) }
    catch (error) { console.error(String(error)); notice('Window picker unavailable') }
    controls = require('./wm/controls').start(desktop, { select, render, inspect, reload, toggleMode, summon, picker, log })
  } catch (error) { stop(); throw error }
  return { inspect, status, logs: () => history.slice(), reconcile: screens, debug: enabled => debugging = !!enabled, summon, stop,
    parkPopup: (win, valid) => enqueue(() => {
      const item = windows.get(win.id)
      if (item?.floating && valid()) park(item)
    }) }
}

module.exports = { start }
