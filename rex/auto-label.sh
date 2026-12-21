# Keeps one auto-label.lua watcher running against this machine's Rex server.
# init.lua starts it on every config load; a second copy exits at once.
# The watcher exits when the server stops, and the next server start
# loads init.lua and starts it again.
#
#   bash auto-label.sh         start the watcher unless it is running
#   bash auto-label.sh stop    stop it and give its panes back "shell"
#
# To turn auto-naming off for good, also remove its line from init.lua.

dir=$(cd "$(dirname "$0")" && pwd)
state=${XDG_STATE_HOME:-$HOME/.local/state}/rex
pidfile=$state/auto-label.pid
mkdir -p "$state" || exit 1

rex=$(command -v rex) || rex=$HOME/.local/bin/rex
[ -x "$rex" ] || rex="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
rex() { "$rex" --autostart=false "$@"; }

running() {
  local pid
  pid=$(cat "$pidfile" 2>/dev/null) && [ -n "$pid" ] && [ "$pid" != $$ ] &&
    ps -p "$pid" -o command= 2>/dev/null | grep -q 'auto-label\.'
}

case ${1:-start} in
start)
  running && exit 0
  echo $$ >"$pidfile"
  # init.lua runs while the server starts, so wait for it to listen.
  for _ in $(seq 60); do
    rex ls >/dev/null 2>&1 && break
    sleep 1
  done
  export HOSTNAME # Pass Bash's hostname to the Lua watcher.
  # exec keeps this PID, so the pidfile names the watcher itself.
  exec "$rex" --autostart=false do "$dir/auto-label.lua" --all >"$state/auto-label.log" 2>&1
  ;;
stop)
  if running; then kill "$(cat "$pidfile")"; fi
  rm -f "$pidfile"
  rex do "$dir/auto-label.lua" reset=true
  ;;
*)
  echo "usage: bash auto-label.sh [start|stop]" >&2
  exit 2
  ;;
esac
