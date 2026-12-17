// Hammerspoon 2. Keep unrelated shortcuts available if a module fails.
const started = []
const reloadKey = 'configReloadRequested'
function reload() {
  hs.userdefaults.set(reloadKey, Date.now())
  hs.reload()
}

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

async function startSpoonWM() {
  // Copy the old state once. A cleared mode override must stay cleared on reload.
  const prefs = hs.userdefaults
  if (!prefs.get('spoonwm.migrated')) {
    for (const name of ['mode', 'layout', 'popups']) {
      const old = prefs.get('localWM.' + name), key = 'spoonwm.' + name
      if (old != null && prefs.get(key) == null) prefs.set(key, old)
    }
    prefs.set('spoonwm.migrated', true)
  }

  const checkout = hs.fs.homeDirectory() + '/projects/SpoonWM/SpoonWM.spoon2'
  const spoonwm = await hs.spoons.use('SpoonWM', {
    source: 'inwonakng/SpoonWM',
    path: hs.fs.exists(checkout) ? checkout : undefined,
    config: { ...require('./spoonwm'), rex: require('./rex'), reload },
    start: true,
  })
  globalThis.spoonwm = spoonwm
  start('./edit-popup', spoonwm)
  if (requested && Date.now() - requested < 15000) notice('Hammerspoon 2 reloaded')
}

const requested = hs.userdefaults.get(reloadKey)
if (requested) hs.userdefaults.clear(reloadKey)
hs.ipc.start()
const { notice } = require('./overlay')
if (!hs.permissions.checkAccessibility()) {
  hs.permissions.requestAccessibility()
  notice('Grant Hammerspoon 2 Accessibility access, then reload the config.', 6)
} else {
  startSpoonWM().catch(error => {
    console.error(`SpoonWM: ${error}\n${error.stack || ''}`)
    notice('SpoonWM failed to start. Check the Hammerspoon 2 console.', 5)
  })
  start('./scroll')
  start('./hints')
}
