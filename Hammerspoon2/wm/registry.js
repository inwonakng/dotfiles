// Filter notifications can precede readable AX attributes, or miss windows
// already open at startup. Enumerate the owning app independently of the filter.
const appEvents = ['didLaunch', 'didActivate', 'didHide', 'didUnhide', 'didChangeActivationPolicy']
const retryDelays = [0.1, 0.2, 0.4]

function create(windows, { track, drop, invalidate, titleChanged, refresh }) {
  const processes = new Map(), dirty = new Set(), titles = new Set(), terminated = new Set()
  const ignored = new Set([...hs.window.allWindowsIgnore, 'org.pqrs.Karabiner-AXNotifier'])
  let full = false

  function eligible(app) {
    return app && app.pid !== hs.appinfo.pid && !ignored.has(app.bundleID) &&
      (app.kind === 'standard' || app.kind === 'accessory')
  }
  function request(pid) {
    if (pid) {
      const process = processes.get(pid)
      if (process && !process.timer) process.attempts = 0
      dirty.add(pid)
    } else full = true
    refresh()
  }
  function appChanged(app) { request(app?.pid) }
  function quit(app) {
    if (app) terminated.add(app.pid)
    else full = true
    refresh()
  }
  function title(win) {
    titles.add(win.id)
    request(win.pid)
  }
  function forget(process) {
    process.timer?.stop()
    if (process.observer) hs.ax.off(process.observer, 'AXWindowCreated', process.created)
    processes.delete(process.app.pid)
  }
  function retry(process) {
    if (process.timer || process.attempts >= retryDelays.length) return
    process.timer = hs.timer.doAfter(retryDelays[process.attempts++], () => {
      process.timer = undefined
      dirty.add(process.app.pid)
      refresh()
    })
  }

  function scan(process, spaces) {
    const { app } = process
    const { pid, isHidden } = app
    let changed = false
    const ax = process.observer || app.axElement()
    if (ax && !process.observer && !process.unsupported) {
      try {
        hs.ax.on(ax, 'AXWindowCreated', process.created)
        process.observer = ax
      } catch (error) {
        // Keep the window filter as a fallback for apps without AX notifications.
        process.unsupported = ['kAXErrorNotificationUnsupported', 'kAXErrorAPIDisabled'].includes(error.code)
      }
    }
    const native = ax?.attributeValue('AXWindows')
    const seen = new Set()
    let incomplete = !native || (!process.observer && !process.unsupported)
    for (const win of app.allWindows) {
      if (!win.isStandard || !win.id) continue
      seen.add(win.id)
      let item = windows.get(win.id)
      if (item && item.pid !== pid) { drop(item); item = undefined; changed = true }
      if (!item) {
        item = track(win)
        if (!item) { incomplete = true; continue }
        changed = true
      }
      item.window = win
      item.missing = false
      let reason
      if (isHidden) reason = 'hidden'
      else if (win.isMinimized) reason = 'minimized'
      else if (win.isFullscreen) reason = 'fullscreen'
      else if (spaces) {
        const membership = win.spaces
        if (!membership.length) { incomplete = true; reason = item.inactive || 'unknown' }
        else if (!membership.some(s => s.isCurrent)) reason = 'space'
      }
      if (item.inactive !== reason) {
        item.inactive = reason
        invalidate(item)
        changed = true
      }
      if (titles.has(win.id) && titleChanged(item)) changed = true
    }
    // A transient failure or a single omission must not lose the saved slot.
    for (const item of windows.values()) {
      if (!native || item.pid !== pid || seen.has(item.id)) continue
      const win = hs.window.forID(item.id)
      if (win?.pid === pid) item.missing = false
      else if (item.missing) { drop(item); changed = true; continue }
      else item.missing = true
      incomplete = true
    }
    if (native && native.filter(e => e.subrole === 'AXStandardWindow').length > seen.size) incomplete = true
    if (incomplete || (!seen.size && app.kind === 'standard')) retry(process)
    else {
      process.timer?.stop()
      process.timer = undefined
      process.attempts = 0
    }
    return changed
  }

  function sync(force) {
    let changed = false
    const running = new Map()
    if (force || full) {
      full = false
      for (const app of hs.application.runningApplications()) {
        if (!eligible(app)) continue
        running.set(app.pid, app)
        dirty.add(app.pid)
      }
      for (const [pid, process] of processes) {
        if (!running.has(pid) && !process.app.isRunning) terminated.add(pid)
      }
    }
    for (const pid of terminated) {
      if (processes.has(pid)) forget(processes.get(pid))
      dirty.delete(pid)
      for (const item of windows.values()) {
        if (item.pid === pid) { drop(item); changed = true }
      }
    }
    terminated.clear()
    const spaces = hs.screen.spacesAvailable()
    const pending = [...dirty]
    dirty.clear()
    for (const pid of pending) {
      let process = processes.get(pid)
      if (!process) {
        const app = running.get(pid) || hs.application.fromPID(pid)
        if (!eligible(app)) continue
        process = { app, attempts: 0, created: () => request(pid) }
        processes.set(pid, process)
      }
      if (force) process.attempts = 0
      try {
        if (scan(process, spaces)) changed = true
      } catch (error) {
        console.warn(`Cannot scan windows for ${pid}: ${error}`)
        retry(process)
      }
    }
    titles.clear()
    return changed
  }

  function start() {
    for (const event of appEvents) hs.application.on(event, appChanged)
    hs.application.on('didTerminate', quit)
  }
  function stop() {
    for (const event of appEvents) hs.application.off(event, appChanged)
    hs.application.off('didTerminate', quit)
    for (const process of processes.values()) forget(process)
  }
  return { start, stop, request, title, sync }
}

module.exports = { create }
