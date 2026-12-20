const { rex } = require('./rex')
const { notice } = require('./overlay')
const script = hs.fs.homeDirectory() + '/.config/rex/picker.lua'

// rex do sends newline-delimited JSON. A task callback can split or combine lines.
function stream(host, args, receive, finished) {
  const command = ['--autostart=false', 'do', script, ...args]
  if (host.remote) command.push('--server=' + host.label)
  let pending = ''
  return hs.task.create(rex, command, (code, reason, error) => {
    if (error) console.error(error)
    if (!host.stopped) finished()
  }, null, (channel, data) => {
    if (host.stopped) return
    if (channel === 'stderr') {
      if (data.includes('Error:')) console.error(data)
      return
    }
    const lines = (pending + data).split('\n')
    pending = lines.pop()
    for (const line of lines) {
      if (!line.startsWith('{')) continue
      receive(JSON.parse(line))
    }
  }).start()
}

function disconnect(host) {
  host.stopped = true
  host.live = false
  host.retry?.stop()
  host.reader?.terminate()
  host.writer?.terminate()
}

function servers(changed) {
  const hosts = []
  function stop() {
    hosts.splice(0).forEach(disconnect)
  }
  function connect(host) {
    // Restart both streams together. Never replay a pending close after a disconnect.
    let disconnected = false
    function offline() {
      if (disconnected) return
      disconnected = true
      if (host.waiting) notice(`Lost connection to Rex on ${host.label}`)
      host.live = host.waiting = false
      host.writer?.terminate()
      host.reader?.terminate()
      host.writer = host.reader = null
      host.delay = Math.min((host.delay || 0.5) * 2, 30)
      host.retry = hs.timer.doAfter(host.delay, () => {
        host.retry = null
        connect(host)
      })
      changed()
    }
    function writer(client) {
      host.writer = stream(host, ['--client=' + client, 'select=true'], reply => {
        if (disconnected) return
        host.waiting = false
        if (reply.error) {
          console.error(reply.error)
          notice(reply.error.match(/.{1,60}/gu).slice(0, 4).join('\n'), 5)
        }
      }, offline)
    }
    const args = ['--all']
    if (host.remote) writer(host.client)
    else args.push('discover=true')
    host.reader = stream(host, args, message => {
      if (disconnected) return
      if (message.client) {
        host.label = message.client
        writer(message.client)
        hosts.splice(1).forEach(disconnect)
        for (const label of Object.values(message.hosts)) {
          const remote = { label, remote: true, client: message.client }
          hosts.push(remote)
          connect(remote)
        }
      } else {
        host.children = message.sessions
        host.live = true
        host.delay = 0
      }
      changed()
    }, offline)
    changed()
  }
  function start() {
    if (hosts.length) return
    hosts.push({ label: 'local' })
    connect(hosts[0])
  }
  function send(host, target) {
    if (!host.live || !host.writer?.isRunning) {
      notice(`Cannot reach Rex on ${host.label}`)
      return false
    }
    host.waiting = true
    host.writer.sendInput(JSON.stringify(target) + '\n')
    return true
  }
  return { hosts, start, send, stop }
}

module.exports = { servers }
