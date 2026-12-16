const { watch, unwatch } = require('./input')
const { notice } = require('./overlay')
const appID = 'com.superlogical.rex'
const rex = '/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
const targets = { a: 'agents', q: 'scratch', c: 'chat' }
const remembered = new Map(), editor = 'hs-edit-popup'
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
  const client = await waitFor(async () => (await json('client', 'ls', '--json')).clients
    .find(c => c.info?.kind === 'app' && c.principal.pid === app.pid)?.client_id, 'Rex Mac client unavailable')
  const known = new Set((await sessions()).map(s => s.session_id))
  const windows = new Set(app.allWindows.map(w => w.id))
  check()
  await run('-C', client, 'do', 'client.window.new')
  win = await waitFor(() => {
    const fresh = app.allWindows.filter(w => w.id && w.isStandard && !windows.has(w.id))
    if (fresh.length > 1) throw new Error('Multiple Rex windows opened at once')
    return fresh[0]
  }, 'Rex did not open a new window')

  async function configure(ensureFocus) {
    const starter = await waitFor(async () => {
      const fresh = (await sessions()).filter(s => !known.has(s.session_id))
      if (fresh.length > 1) throw new Error('Multiple Rex sessions opened at once')
      if (fresh.length && matches(win.title, fresh[0].label)) return fresh[0].session_id
    }, 'Cannot identify the starter session in the new Rex window')
    const api = method => json('api', 'call', '-s', starter, method)
    const initial = await api('session.view'), block = initial.windows[0]?.focused_block_id
    if (!block) throw new Error('Missing starter shell')
    if (!uninterrupted()) return
    if (!session && target === 'scratch') {
      await run('session', 'rename', starter, target)
      session = { label: target, session_id: starter }
    } else {
      if (!session) {
        const home = hs.fs.homeDirectory()
        if (target === 'agents') {
          let bin = home + '/.local/bin/pi-console'
          if (hs.fs.exists(bin + '-dev')) bin += '-dev'
          await hs.task.runAsync('/usr/bin/env', ['PI_CONSOLE_REX_CLIENT_STEP=1', bin, 'rex', 'overview', block], { timeout: 3 })
        } else if (target === 'chat') await run('new', target, '--cwd', home, '--', 'irssi')
        session = find(app, target, await sessions(), floats).session
        if (!session) throw new Error(`Rex session did not start: ${target}`)
      }
      if (!await ensureFocus()) return
      if (!matches(win.title, initial.label)) throw new Error('Rex starter session changed')
      await run('-C', client, 'do', '-s', starter, '-b', block, 'session.select', 'session_id=' + session.session_id)
    }
    await waitFor(() => matches(win.title, session.label), `Rex did not open ${session.label}`)
    remembered.set(target, win.id)
    if (popup) popup.window = win
    // Clean up only the unchanged, idle starter shell this request created.
    if (starter !== session.session_id && uninterrupted()) {
      const { blocks } = await api('session.list_blocks')
      const process = await json('block', 'call', '-s', starter, '-b', block, 'process')
      if (initial.windows.length === 1 && blocks.length === 1 && blocks[0].block_id === block &&
          ['bash', 'zsh'].includes(process.foreground?.name) && blocks[0].owner === client && blocks[0].label === 'shell' &&
          (await api('session.view')).revision === initial.revision && uninterrupted()) {
        await run('api', 'call', '-s', starter, 'session.destroy', '{"undoable":true}')
      }
    }
  }
  return { win, configure }
}

const showing = popup => popup.window && matches(popup.window.title, editor)
async function openPopup(wm, popup) {
  const win = await wm.summon(editor, popup)
  if (!win || !showing(popup) || hs.window.focusedWindow()?.id !== win.id) throw new Error('Rex popup interrupted')
  hs.task.runAsync(rex, ['wait', '-s', popup.id, popup.block]).then(
    () => { popup.exited = true }, error => { console.warn(String(error)); popup.exited = true })
}

async function closePopup(wm, popup) {
  try {
    if (showing(popup)) await wm.parkPopup(popup.window, () => showing(popup))
  } finally {
    if (popup.block) {
      try { await run('api', 'call', '-s', popup.id, 'block.close', JSON.stringify({ block_id: popup.block })) }
      catch (error) { if (!popup.exited) notice(`Cannot close Rex editor: ${error}`) }
    }
  }
}

function start(wm) {
  let pending
  const swallowed = new Set()
  const summon = target => wm.summon(target).catch(error => {
    console.error(String(error))
    notice(`Cannot summon ${target}: ${String(error).slice(0, 100)}`)
  })
  hs.urlevent.bind('rex-summon', (_, params) => {
    if (Object.values(targets).includes(params.target)) summon(params.target)
  })
  const tap = watch(['keyDown', 'keyUp'], (event, type) => {
    const code = event.keyCode
    if (type === 'keyUp') return swallowed.delete(code)
    if (swallowed.has(code)) return true
    const flags = event.flags, plain = !flags.some(f => ['cmd', 'alt', 'shift', 'fn'].includes(f))
    const leader = plain && flags.includes('ctrl') && code === hs.keycodes.map.w
    if (!pending && !leader) return false
    const app = hs.application.frontmost()
    const armed = pending && pending.pid === app?.pid && Date.now() < pending.deadline
    pending = undefined
    if (!app || app.bundleID === appID) return false
    if (armed) {
      if (leader) return false
      const target = plain && !flags.includes('ctrl') && targets[hs.keycodes.names[code]]
      if (target) hs.timer.doAfter(0, () => summon(target))
    } else if (leader) pending = { pid: app.pid, deadline: Date.now() + 2000 }
    else return false
    swallowed.add(code)
    return true
  })
  return { stop() { unwatch(tap); hs.urlevent.bind('rex-summon', null) } }
}
module.exports = { start, restore, resolve, appID, showing, openPopup, closePopup, sleep }
