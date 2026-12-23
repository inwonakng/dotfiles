const rex = require('./rex')
const { watch, unwatch, presses } = require('./input')
const { notice } = require('./overlay')
const { fs, pasteboard, eventtap } = hs
let active

function editable(e) {
  return e && ['AXTextField', 'AXTextArea', 'AXComboBox'].includes(e.role) && e.subrole !== 'AXSecureTextField' &&
    e.attributeValue('AXProtectedContent') !== true && e.attributeValue('AXEnabled') !== false &&
    e.attributeValue('AXEditable') !== false && e.isAttributeSettable('AXSelectedTextRange') &&
    (e.isAttributeSettable('AXValue') || e.isAttributeSettable('AXSelectedText') || e.attributeValue('AXEditable') === true)
}

function capture() {
  if (eventtap.isSecureInputEnabled()) return
  const win = hs.window.focusedWindow(), e = hs.ax.focusedElement(), app = win?.application
  if (!app || !editable(e) || e.pid !== app.pid) return
  const original = e.attributeValue('AXValue'), range = e.attributeValue('AXSelectedTextRange')
  if (typeof original !== 'string' || !range) return
  let { location, length } = range
  // JS indices and AX ranges both count UTF-16 units. Reject partial surrogate pairs.
  if (![location, length].every(n => Number.isInteger(n) && n >= 0) || location + length > original.length ||
      [location, location + length].some(n => /[\uDC00-\uDFFF]/.test(original.charAt(n)))) return
  const classes = e.role === 'AXTextArea' && app.bundleID === 'com.apple.Safari'
    ? e.attributeValue('AXDOMClassList') ?? [] : []
  const quill = classes.includes('ql-editor')
  // Safari exposes an unselectable newline in empty ProseMirror and Quill editors.
  const placeholder = original === '\n' && !location && !length &&
    ((quill && classes.includes('ql-blank')) || classes.includes('ProseMirror'))
  if (!placeholder && !length) { location = 0; length = original.length }
  return { win, e, app, original, quill, placeholder, range: { location, length }, before: original.slice(0, location),
    initial: original.slice(location, location + length), after: original.slice(location + length) }
}

function valid(s) {
  return active === s && !eventtap.isSecureInputEnabled() && s.e.pid === s.app.pid && editable(s.e) &&
    s.e.attributeValue('AXValue') === s.original
}
function focused(s) {
  return hs.window.focusedWindow()?.id === s.win.id && hs.application.frontmost()?.pid === s.app.pid &&
    s.e.isEqualToElement(hs.ax.focusedElement())
}
function restoreClipboard(s) {
  if (s.count != null && pasteboard.changeCount === s.count) {
    if (!s.clipboard.length) pasteboard.clear()
    else if (!pasteboard.writeItems(s.clipboard)) notice('Could not restore the clipboard')
  }
  s.count = undefined
}
function fail(s, message) {
  if (active !== s) return
  restoreClipboard(s)
  active = undefined
  const detail = message + (s.buffer ? `\nText retained at ${s.buffer}` : '')
  console.warn(detail)
  notice(detail, 6)
}

function textStats(value) {
  if (typeof value !== 'string') return 'unavailable'
  return `length=${value.length}, newlines=${value.match(/\n/g)?.length ?? 0}`
}

async function paste(s, edited) {
  if (!valid(s)) throw new Error('Original input changed. Nothing pasted.')
  s.win.focus()
  s.e.setAttributeValue('AXFocused', true)
  let interrupted = false
  const guard = watch(presses, () => { interrupted = true }, true)
  try {
    const deadline = Date.now() + 1000
    do {
      await rex.sleep(0.05)
      if (interrupted || !guard.isEnabled()) throw new Error('Focus restoration interrupted. Nothing pasted.')
      if (focused(s)) break
    } while (Date.now() < deadline)
  } finally { unwatch(guard) }
  if (!valid(s) || !focused(s)) throw new Error('Could not focus original input. Nothing pasted.')
  if (s.range.length) {
    s.e.setAttributeValue('AXSelectedTextRange', s.range)
    const range = s.e.attributeValue('AXSelectedTextRange')
    if (range?.location !== s.range.location || range.length !== s.range.length || !valid(s) || !focused(s)) {
      throw new Error('Could not restore original selection. Nothing pasted.')
    }
  }
  const expected = s.before + edited + s.after
  if (expected === s.original) return
  if (!edited) eventtap.keyStroke([], 'delete', s.app)
  else {
    const count = pasteboard.changeCount
    s.clipboard = pasteboard.readItems()
    if (!valid(s) || !focused(s) || pasteboard.changeCount !== count || !pasteboard.writeString(edited)) {
      throw new Error('Input or clipboard unavailable. Nothing pasted.')
    }
    s.count = pasteboard.changeCount
    eventtap.keyStroke(['cmd'], 'v', s.app)
  }
  // Quill drops one final LF on paste. Safari reports two LFs per paragraph break.
  const quillValue = s.quill
    ? s.before + edited.replace(/\n$/, '').replace(/\n/g, '\n\n') + (s.placeholder ? '' : s.after)
    : expected
  const deadline = Date.now() + 1000
  let value
  do {
    await rex.sleep(0.05)
    value = s.e.attributeValue('AXValue')
    if (value === expected || (value !== s.original && value === quillValue)) return restoreClipboard(s)
  } while (Date.now() < deadline)
  const normalized = quillValue === expected ? '' : `, Quill (${textStats(quillValue)})`
  console.warn(`Paste verification: expected (${textStats(expected)})${normalized}, actual (${textStats(value)})`)
  throw new Error('Paste could not be confirmed; it will not be retried.')
}

async function launch(spoonwm, s) {
  const nvim = [fs.homeDirectory() + '/.local/bin', '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin']
    .map(dir => fs.pathToAbsolute(dir + '/nvim')).find(path => path && fs.isFile(path))
  if (!nvim) throw new Error('Neovim was not found')
  const helpers = fs.pathToAbsolute(hs.appinfo.configDir) + '/'
  const { stdout } = await hs.task.runAsync('/usr/bin/mktemp', ['-d', fs.tempDirectory() + '/hs-edit-popup.XXXXXX'])
  const directory = stdout.trimEnd()
  if (!directory || !fs.isDirectory(directory)) throw new Error('Cannot create private editor directory')
  if (!s.uninterrupted() || !valid(s) || !focused(s)) { fs.rmdir(directory); return }
  if (!fs.write(directory + '/buffer.txt', s.initial)) throw new Error('Cannot write editor buffer')
  s.buffer = directory + '/buffer.txt'
  const popup = { directory, size: { w: 710, h: 200 }, uninterrupted: s.uninterrupted,
    command: ['/bin/bash', helpers + 'edit-popup.sh', nvim, helpers + 'edit-popup-nvim.lua', directory] }
  let result, refocus
  try {
    try {
      const app = await rex.openPopup(spoonwm, popup)
      for (const event of s.keys) event.post(app)
    } finally { s.keys = undefined }
    while (!result) {
      result = fs.read(directory + '/result')
      if (!rex.showing(popup) || !hs.window.forID(popup.window.id) || (!result && popup.exited)) result = 'cancel\n'
      if (!result) await rex.sleep(0.15)
    }
    const win = hs.window.focusedWindow()
    refocus = !win || win.id === popup.window.id
  } finally { await rex.closePopup(spoonwm, popup) }
  if (result === 'apply\n') {
    const edited = fs.read(s.buffer)
    if (edited == null) throw new Error('Cannot read edited text')
    await paste(s, edited)
  } else if (result === 'cancel\n') {
    if (refocus && valid(s)) { s.win.focus(); s.e.setAttributeValue('AXFocused', true) }
  } else throw new Error('Neovim did not exit successfully. Nothing pasted.')
  for (const name of ['buffer.txt', 'ready', 'apply', 'result', 'result.tmp']) {
    if (fs.exists(directory + '/' + name)) fs.deletePath(directory + '/' + name)
  }
  fs.rmdir(directory)
}

// Capture from Ctrl-O itself, including the time before Rex starts opening.
function bufferKey(s, event, type) {
  if (type === 'keyUp') {
    if (!s.held.delete(event.keyCode)) return false
  } else if (type === 'keyDown' && !event.flags.some(f => f === 'cmd' || f === 'alt')) {
    s.held.add(event.keyCode)
  } else {
    // Leave clicks and app/workspace shortcuts to macOS.
    s.keys = undefined
    return false
  }
  const front = hs.window.focusedWindow()
  const allowed = front?.id === s.win.id || front?.application?.bundleID === rex.appID
  const copy = allowed && s.uninterrupted() && event.duplicate()
  if (!copy) { s.keys = undefined; return false }
  s.keys.push(copy)
  return true
}

function start(spoonwm) {
  let swallowed = false
  const tap = watch([...presses, 'keyUp'], (event, type) => {
    const key = type === 'keyDown' || type === 'keyUp'
    if (key && swallowed && event.keyCode === hs.keycodes.map.o) {
      if (type === 'keyUp') swallowed = false
      return true
    }
    if (active?.keys) return bufferKey(active, event, type)
    if (type !== 'keyDown' || event.keyCode !== hs.keycodes.map.o) return false
    const flags = event.flags
    if (active || !flags.includes('ctrl') || flags.some(f => ['cmd', 'alt', 'shift', 'fn'].includes(f))) return false
    let s
    try { s = capture() } catch (error) { console.warn(String(error)) }
    if (!s) return false
    active = s
    s.keys = []
    s.held = new Set()
    s.uninterrupted = () => active === s && !!s.keys && tap.isEnabled() && !eventtap.isSecureInputEnabled()
    swallowed = true
    hs.timer.doAfter(0, () => launch(spoonwm, s).then(() => { active = undefined }, error => fail(s, String(error))))
    return true
  })
  return { stop() {
    unwatch(tap)
    if (active) fail(active, 'Hammerspoon stopped; automatic paste-back cancelled.')
  } }
}
module.exports = { start }
