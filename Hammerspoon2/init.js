// Hammerspoon 2 (1.0.0-beta.9). Keep unrelated shortcuts available if a module fails.
const started = []
const reloadKey = 'configReloadRequested'
const reloadHotkey = hs.hotkey.bind(['alt', 'ctrl', 'shift'], 'r', () => {
  hs.userdefaults.set(reloadKey, Date.now())
  hs.reload()
})

function start(path, ...args) {
  try {
    const module = require(path).start(...args)
    started.push(module)
    return module
  } catch (error) {
    console.error(`${path}: ${error}\n${error.stack || ''}`)
  }
}

hs.onShutdown = () => {
  for (const module of started.reverse()) {
    try { module.stop() } catch (error) { console.error(String(error)) }
  }
}

hs.ipc.start()
const { notice } = require('./overlay')
if (!hs.permissions.checkAccessibility()) {
  hs.permissions.requestAccessibility()
  notice('Grant Hammerspoon 2 Accessibility access, then reload the config.', 6)
} else {
  globalThis.wm = start('./wm.js')
  if (globalThis.wm) {
    start('./rex', globalThis.wm)
    start('./edit-popup', globalThis.wm)
  } else notice('Window manager failed to start. Check the Hammerspoon 2 console.', 5)
  start('./scroll')
  start('./hints')
}

const requested = hs.userdefaults.get(reloadKey)
if (requested) {
  hs.userdefaults.clear(reloadKey)
  if (globalThis.wm && Date.now() - requested < 15000) notice('Hammerspoon 2 reloaded')
}
