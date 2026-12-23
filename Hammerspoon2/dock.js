// macOS can keep reserving space for an auto-hidden Dock after login or wake,
// which leaves a gap beside tiled windows. Restarting the Dock clears it.
const restartKey = 'dock.restartedAt', cooldownMs = 10 * 60 * 1000
const checkDelays = [5, 30], confirmSeconds = 3
const minReserved = 20 // A healthy hidden Dock can still reserve a few points.

function reserved() {
  return hs.screen.all().some(({ frame: f, fullFrame: full }) => Math.max(
    full.y + full.h - f.y - f.h, f.x - full.x, full.x + full.w - f.x - f.w) >= minReserved)
}

function start() {
  const timers = new Set()
  let stopped = false
  function after(seconds, action) {
    const timer = hs.timer.doAfter(seconds, () => {
      timers.delete(timer)
      action().catch(error => console.error(`Dock check: ${error}`))
    })
    timers.add(timer)
  }
  function clear() {
    for (const timer of timers) timer.stop()
    timers.clear()
  }

  async function check() {
    if (reserved()) after(confirmSeconds, repair)
  }
  async function repair() {
    if (!reserved() || Date.now() - (hs.userdefaults.get(restartKey) || 0) < cooldownMs) return
    const { stdout } = await hs.task.runAsync('/usr/bin/defaults', ['read', 'com.apple.dock', 'autohide'], { timeout: 3 })
    if (stopped || stdout.trim() !== '1') return
    hs.userdefaults.set(restartKey, Date.now())
    console.log('Restarting the Dock: it is hidden but still reserves screen space')
    await hs.task.runAsync('/usr/bin/killall', ['Dock'], { timeout: 3 })
  }
  function schedule() {
    clear()
    for (const delay of checkDelays) after(delay, check)
  }

  const events = ['systemDidWake', 'screensDidWake']
  for (const event of events) hs.power.on(event, schedule)
  schedule()
  return { stop() {
    stopped = true
    clear()
    for (const event of events) hs.power.off(event, schedule)
  } }
}

module.exports = { start }
