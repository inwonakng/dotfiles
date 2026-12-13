#!/usr/bin/env bash
# Apply visual settings to Rex.app, mirroring ../ghostty/config.ghostty.
#
# Rex for Mac keeps these in its preferences, not in init.lua, so this script
# sets them through the CLI. It is one-way: changes made in Rex's Settings
# window are not written back here.
#
# Requires Rex.app running with Settings > General > Remote Control on.
# Usage: bash ~/dotfiles/rex/apply-settings.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ghostty_config="$here/../ghostty/config.ghostty"
theme_name="dotfiles"

REX="$(command -v rex || true)"
if [[ -z "$REX" ]]; then
  REX="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
fi
if [[ ! -x "$REX" ]]; then
  echo "rex CLI not found" >&2
  exit 1
fi

set_() {
  echo "  $*"
  "$REX" do "$@" >/dev/null
}

# Theme: reuse the colors from the Ghostty config so there is one source.
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
theme_file="$tmpdir/$theme_name"
grep -E '^(palette|background|foreground|cursor-color|cursor-text|selection-background|selection-foreground) *=' \
  "$ghostty_config" >"$theme_file"

echo "theme"
# Import replaces the theme with the same name and selects it as the dark theme.
set_ client.theme.import path="$theme_file"
# Ghostty uses one theme regardless of system appearance; stay on the dark one.
set_ client.setting.interface.appearance.scheme value=dark

echo "typography"
set_ client.setting.terminal.typography.font value="BlexMono Nerd Font"
set_ client.setting.terminal.typography.style value="Light"
set_ client.setting.terminal.typography.size value=15
set_ client.setting.terminal.advanced_fonts.smoothing value=true # font-thicken

echo "cursor"
set_ client.setting.terminal.cursor.style value=block

echo "interface"
# Rex has no tab-height setting; keep the tab bar visible but as slim as possible.
set_ client.setting.interface.toolbar.auto_hide_toolbar value=always_show
set_ client.setting.interface.panes.density value=compact
set_ client.setting.interface.panes.headers value=hidden
set_ client.setting.interface.tabs.count value=0
# Keep requested split sizes (e.g. pi-console's 34-column sidebar) instead of evening panes out.
set_ client.setting.interface.splits_focus.autobalance value=false

echo "quick terminal"
# Hammerspoon's Ctrl-O editor runs in the quick terminal; hide its traffic lights
# and pane header. There is no CLI action for this one, so it is written to
# Rex's preferences and takes effect the next time Rex launches.
echo "  Workspace.quickTerminalToolbarBehavior hidden (applies after relaunching Rex)"
defaults write com.superlogical.rex Workspace.quickTerminalToolbarBehavior -string hidden

echo "notifications"
# No system notifications or sounds for any program status; tab and Dock badge activity is unchanged.
for status in working blocked error done; do
  set_ "client.setting.notifications.activity.status_$status" notifications=false sound=false
done

echo "done"
