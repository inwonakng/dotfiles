const { eventtap } = hs
const presses = ['keyDown', 'leftMouseDown', 'rightMouseDown', 'otherMouseDown']

// Callers return true for handled events. Hammerspoon 2 uses false to consume.
function watch(names, handle, listenOnly = false) {
  const types = names.map(name => eventtap.eventTypes[name])
  const tap = eventtap.addWatcher(types, event => {
    return handle(event, event.name) ? eventtap.consume : eventtap.emit
  }, listenOnly)
  if (!tap?.start().isEnabled()) {
    if (tap) eventtap.removeWatcher(tap)
    throw new Error(`Cannot watch ${names.join(', ')}. Check Accessibility permission.`)
  }
  return tap
}

function unwatch(tap) {
  if (tap) eventtap.removeWatcher(tap)
}

function debounce(seconds, action) {
  let timer
  return () => {
    timer?.stop()
    timer = hs.timer.doAfter(seconds, action)
  }
}

module.exports = { watch, unwatch, presses, debounce }
