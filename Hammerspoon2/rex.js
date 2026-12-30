const { notice } = require('./overlay')
const appID = 'com.superlogical.rex'
const rex = '/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
const remembered = new Map(), editor = 'hs-edit-popup', scratchNotes = 'hs-scratch-notes'
const matches = (title, label) => title === label || title?.endsWith(' - ' + label)
const sleep = seconds => new Promise(resolve => hs.timer.doAfter(seconds, resolve))
const run = async (...args) => (await hs.task.runAsync(rex, args, { timeout: 3 })).stdout
const json = async (...args) => JSON.parse(await run(...args))
const sessions = async () => (await json('ls', '--json')).sessions || []

// Rex keeps a window open when its session ends and shows another session in it.
async function closeOnExit(win, target) {
  await hs.task.runAsync(rex, ['wait', '1', '-s', target])
  if (remembered.get(target) !== win.id) return
  const view = await json('api', 'call', '-s', target, 'session.view').catch(() => null)
  if (view?.windows?.length) return
  remembered.delete(target)
  win.close()
  // Rex can keep the empty session, which the next summon would reopen without nvim.
  if (view) await run('kill', target).catch(() => {})
}

function remember(target, win) {
  const known = remembered.get(target) === win.id
  remembered.set(target, win.id)
  if (target === scratchNotes && !known) closeOnExit(win, target).catch(error => console.warn(String(error)))
}

function restore(win, record) {
  const target = record.summoned
  if (win.application?.bundleID !== appID || win.id !== record.id || win.pid !== record.pid) return false
  if (!matches(win.title, target)) return false
  remember(target, win)
  return true
}

// A tile identifies a session to attach to, never a window to move.
function find(app, target, list, floats) {
  const session = list.find(s => s.label === target)
  if (!session) return {}
  const windows = app.allWindows.filter(w => w.isStandard && matches(w.title, target) && floats.get(w.id) === app.pid)
  return { session, win: windows.find(w => w.id === remembered.get(target)) || windows[0] }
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
    remember(target, win)
    return { win }
  }
  if (!session && ['scratch', scratchNotes].includes(target)) {
    check()
    const args = []
    if (target === scratchNotes) {
      args.push('--cwd', hs.fs.homeDirectory(), '--env', 'NVIM_NO_PERSISTENCE=1', '--', 'nvim', '+ScratchNote')
    }
    await run('new', target, ...args)
    session = (await sessions()).find(s => s.label === target)
    if (!session) throw new Error(`Rex session did not start: ${target}`)
  }
  const client = await waitFor(async () => (await json('client', 'ls', '--json')).clients
    .find(c => c.info?.kind === 'app' && c.principal.pid === app.pid)?.client_id, 'Rex Mac client unavailable')
  if (!win) {
    const windows = new Set(app.allWindows.map(w => w.id))
    check()
    await run('-C', client, 'do', 'client.window.new')
    win = await waitFor(() => {
      const fresh = app.allWindows.filter(w => w.id && w.isStandard && !windows.has(w.id))
      if (fresh.length > 1) throw new Error('Multiple Rex windows opened at once')
      return fresh[0]
    }, 'Rex did not open a new window')
  }

  async function configure(ensureFocus) {
    if (target === 'ubipi' || !matches(win.title, target)) {
      check()
      let selection = { session_id: session?.session_id }
      if (target === 'ubipi') {
        const bin = hs.fs.homeDirectory() + '/.local/bin/ubipi'
        const result = await hs.task.runAsync(bin, ['rex', 'ensure-overview'], { timeout: 3 })
        selection = JSON.parse(result.stdout).select
        if (!selection?.session_id || !selection.window_id) throw new Error('Missing Rex overview for ubipi')
      }
      if (!await ensureFocus()) return
      check()
      await run('-C', client, 'do', 'session.select', '--args', JSON.stringify(selection))
      await waitFor(() => matches(win.title, target), `Rex did not open ${target}`)
    }
    remember(target, win)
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

const shortcuts = [['a', 'ubipi', 'ubipi'], ['q', 'Scratch', 'scratch'], ['n', 'Notes', scratchNotes]]
module.exports = { restore, resolve, appID, shortcuts, showing, openPopup, closePopup, sleep }
