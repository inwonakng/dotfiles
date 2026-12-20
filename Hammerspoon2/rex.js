const { notice } = require('./overlay')
const appID = 'com.superlogical.rex'
const rex = '/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
const remembered = new Map(), editor = 'hs-edit-popup', scratchNotes = 'hs-scratch-notes'
const matches = (title, label) => title === label || title?.endsWith(' - ' + label)
const sleep = seconds => new Promise(resolve => hs.timer.doAfter(seconds, resolve))
const run = async (...args) => (await hs.task.runAsync(rex, args, { timeout: 3 })).stdout
const json = async (...args) => JSON.parse(await run(...args))
const sessions = async () => (await json('ls', '--json')).sessions || []

function restore(win, record) {
  const target = record.summoned
  if (win.application?.bundleID !== appID || win.id !== record.id || win.pid !== record.pid) return false
  if (!matches(win.title, target) && !(target === 'agents' && /(^| - )agents-.+/.test(win.title))) return false
  remembered.set(target, win.id)
  return true
}

// A tile identifies a session to attach to, never a window to move.
function find(app, target, list, floats) {
  let fallback, open, found
  const windows = app.allWindows
  for (const session of list) {
    if (session.label !== target && !(target === 'agents' && /^agents-.+/.test(session.label))) continue
    fallback ||= session
    for (const win of windows) {
      if (!win.isStandard || !matches(win.title, session.label)) continue
      open ||= session
      if (floats.get(win.id) !== app.pid) continue
      if (remembered.get(target) === win.id) return { win, session }
      found ||= { win, session }
    }
  }
  return found || { session: open || fallback }
}

async function waitFor(check, message) {
  const deadline = Date.now() + 3000
  do {
    const value = await check()
    if (value) return value
    await sleep(0.04)
  } while (Date.now() < deadline)
  throw new Error(message)
}

async function preparePopup(popup, session, check) {
  check()
  if (!session) {
    const output = await run('new', editor, '--window', 'Idle', '--shell=none', '--', '/usr/bin/tail', '-f', '/dev/null')
    session = { label: editor, session_id: output.match(/\S+/)?.[0] }
  }
  popup.id = session.session_id
  if (!popup.id) throw new Error('Missing Rex editor session')
  const split = await json('run', '-s', popup.id, '-w', 'Idle', '--split=right', '--json', '--cwd', popup.directory,
    '--shell=none', '--keep-open', '--', ...popup.command)
  popup.block = split.block_ids?.[0]
  if (!popup.block) throw new Error('Missing Rex editor block')
  await run('zoom', '-s', popup.id, '--on', popup.block)
  await waitFor(() => {
    check()
    if (hs.fs.exists(popup.directory + '/result')) throw new Error('Neovim exited during startup')
    return hs.fs.exists(popup.directory + '/ready')
  }, 'Neovim did not become ready')
  return session
}

async function resolve(target, uninterrupted, floats, popup) {
  function check() { if (!uninterrupted()) throw new Error('Rex summon interrupted') }
  let app = hs.application.matchingBundleID(appID)
  if (!app) {
    if (!await hs.application.launchOrFocus(appID)) throw new Error('Cannot launch Rex')
    app = await waitFor(() => hs.application.matchingBundleID(appID), 'Rex did not launch')
  }
  let { win, session } = find(app, target, await sessions(), floats)
  if (popup) {
    session = await preparePopup(popup, session, check)
    if (win) popup.window = win
  }
  if (win) {
    remembered.set(target, win.id)
    return { win }
  }
  if (!session && ['scratch', 'chat', scratchNotes].includes(target)) {
    check()
    const args = []
    if (target === 'chat') args.push('--cwd', hs.fs.homeDirectory(), '--', 'irssi')
    if (target === scratchNotes) {
      args.push('--cwd', hs.fs.homeDirectory(), '--env', 'NVIM_NO_PERSISTENCE=1', '--', 'nvim', '+ScratchNote')
    }
    await run('new', target, ...args)
    session = (await sessions()).find(s => s.label === target)
    if (!session) throw new Error(`Rex session did not start: ${target}`)
  }
  const client = await waitFor(async () => (await json('client', 'ls', '--json')).clients
    .find(c => c.info?.kind === 'app' && c.principal.pid === app.pid)?.client_id, 'Rex Mac client unavailable')
  const windows = new Set(app.allWindows.map(w => w.id))
  check()
  await run('-C', client, 'do', 'client.window.new')
  win = await waitFor(() => {
    const fresh = app.allWindows.filter(w => w.id && w.isStandard && !windows.has(w.id))
    if (fresh.length > 1) throw new Error('Multiple Rex windows opened at once')
    return fresh[0]
  }, 'Rex did not open a new window')

  async function configure(ensureFocus) {
    // New Rex windows can show an existing session. Never rename or destroy it.
    if (!session && target === 'agents') {
      const list = await sessions()
      const source = await waitFor(() => list.find(s => matches(win.title, s.label)),
        'Cannot identify the Rex window for Pi Console')
      const view = await json('api', 'call', '-s', source.session_id, 'session.view')
      const block = view.windows.find(w => w.window_id === view.active_window_id)?.focused_block_id
      if (!block) throw new Error('Missing Rex block for Pi Console')
      check()
      let bin = hs.fs.homeDirectory() + '/.local/bin/pi-console'
      if (hs.fs.exists(bin + '-dev')) bin += '-dev'
      await hs.task.runAsync('/usr/bin/env', ['PI_CONSOLE_REX_CLIENT_STEP=1', bin, 'rex', 'overview', block], { timeout: 3 })
      session = find(app, target, await sessions(), floats).session
      if (!session) throw new Error('Rex session did not start: agents')
    }
    if (!matches(win.title, session.label)) {
      if (!await ensureFocus()) return
      check()
      await run('-C', client, 'do', 'session.select', 'session_id=' + session.session_id)
      await waitFor(() => matches(win.title, session.label), `Rex did not open ${session.label}`)
    }
    remembered.set(target, win.id)
    if (popup) popup.window = win
  }
  return { win, configure }
}

const showing = popup => popup.window && matches(popup.window.title, editor)
async function openPopup(spoonwm, popup) {
  const win = await spoonwm.summon(editor, popup)
  const app = win?.application
  if (!popup.uninterrupted() || app?.bundleID !== appID || hs.application.frontmost()?.pid !== app.pid ||
      !showing(popup) || hs.window.focusedWindow()?.id !== popup.window.id || win.id !== popup.window.id ||
      hs.fs.exists(popup.directory + '/result')) throw new Error('Rex popup interrupted')
  hs.task.runAsync(rex, ['wait', '-s', popup.id, popup.block]).then(
    () => { popup.exited = true }, error => { console.warn(String(error)); popup.exited = true })
  return app
}

async function closePopup(spoonwm, popup) {
  try {
    if (showing(popup)) await spoonwm.parkPopup(popup.window, () => showing(popup))
  } finally {
    if (popup.block) {
      try { await run('api', 'call', '-s', popup.id, 'block.close', JSON.stringify({ block_id: popup.block })) }
      catch (error) { if (!popup.exited) notice(`Cannot close Rex editor: ${error}`) }
    }
  }
}

const shortcuts = [['a', 'Agents', 'agents'], ['q', 'Scratch', 'scratch'], ['c', 'Chat', 'chat'], ['n', 'Notes', scratchNotes]]
module.exports = { restore, resolve, appID, rex, shortcuts, showing, openPopup, closePopup, sleep }
