// Filter notifications can precede readable AX attributes, or miss windows
// already open at startup. Enumerate the owning app independently of the filter.
const appEvents = ['didLaunch', 'didActivate', 'didHide', 'didUnhide', 'didChangeActivationPolicy']
const retryDelays = [0.1, 0.2, 0.4]
const missingGraceMs = 500
const recoveryRetryMs = 2000

function create(windows, { track, drop, forgetMissing, invalidate, titleChanged, refresh, log }) {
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
  function retry(process, deadline) {
    if (process.timer) return
    let delay = retryDelays[process.attempts]
    if (delay != null) process.attempts++
    else if (deadline == null) return
    else delay = Math.max(0.01, (deadline - Date.now()) / 1000)
    process.timer = hs.timer.doAfter(delay, () => {
      process.timer = undefined
      dirty.add(process.app.pid)
      refresh()
    })
  }

  function scan(process, spaces, recovering) {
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
    let incomplete = !native || (!process.observer && !process.unsupported), deadline
    function retryAt(time) { deadline = Math.min(deadline ?? time, time) }
    function observe(item, win) {
      item.window = win
      item.missingSince = undefined
      let reason
      if (isHidden) reason = 'hidden'
      else if (win.isMinimized) reason = 'minimized'
      else if (win.isFullscreen) reason = 'fullscreen'
      else if (spaces) {
        const membership = win.spaces
        if (!membership.length) { retryAt(Date.now() + recoveryRetryMs); reason = 'unknown' }
        else if (!membership.some(s => s.isCurrent)) reason = 'space'
      }
      if (item.inactive !== reason) {
        if (reason) log('inactive', item, 'reason=' + reason)
        else log('recovered', item, 'from=' + item.inactive)
        item.inactive = reason
        invalidate(item)
        changed = true
      }
      if (titles.has(win.id) && titleChanged(item)) changed = true
    }
    function discover(win) {
      if (!win?.isStandard || !win.id || seen.has(win.id)) return
      seen.add(win.id)
      let item = windows.get(win.id)
      if (item && item.pid !== pid) { drop(item, 'id-reused'); item = undefined; changed = true }
      if (!item) {
        item = track(win)
        if (!item) { incomplete = true; return }
        log('track', item)
        changed = true
      }
      observe(item, win)
    }
    for (const win of app.allWindows) discover(win)
    // Safari web apps can omit the main window from both AXWindows and allWindows.
    const expected = native?.filter(e => e.subrole === 'AXStandardWindow').length ?? 0
    const omitted = [...windows.values()].some(item => item.pid === pid && !seen.has(item.id))
    if (omitted || seen.size < expected || (!seen.size && app.kind === 'standard')) {
      discover(app.mainWindow)
      discover(app.focusedWindow)
      if (seen.size < expected) incomplete = true
    }
    for (const item of windows.values()) {
      if (item.pid !== pid || seen.has(item.id)) continue
      const win = hs.window.forID(item.id)
      if (win?.pid === pid) {
        observe(item, win)
        incomplete = true
        continue
      }
      const now = Date.now()
      if (item.missingSince == null) {
        item.missingSince = now
        item.inactive = 'missing'
        log('missing', item)
        invalidate(item)
        changed = true
      }
      // Space membership is independent of AX enumeration. Keep retrying this
      // app while the ID still exists or AX couldn't answer at all.
      if (!native || (spaces && hs.window.spacesForID(item.id).length)) {
        retryAt(now + recoveryRetryMs)
        continue
      }
      if (recovering) continue
      const expires = item.missingSince + missingGraceMs
      if (now >= expires) { drop(item, 'missing'); changed = true; continue }
      retryAt(expires)
    }
    if (deadline != null || incomplete || (!seen.size && app.kind === 'standard')) retry(process, deadline)
    else {
      process.timer?.stop()
      process.timer = undefined
      process.attempts = 0
    }
    return changed
  }

  function sync(force, recovering) {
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
        if (!recovering && !running.has(pid) && !process.app.isRunning) terminated.add(pid)
      }
    }
    for (const pid of terminated) {
      if (processes.has(pid)) forget(processes.get(pid))
      forgetMissing(pid)
      dirty.delete(pid)
      for (const item of windows.values()) {
        if (item.pid === pid) { drop(item, 'terminated'); changed = true }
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
        if (scan(process, spaces, recovering)) changed = true
      } catch (error) {
        log('scan failed pid=' + pid)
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
