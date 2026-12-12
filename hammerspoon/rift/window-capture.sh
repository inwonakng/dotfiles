#!/bin/sh
set -eu
source=$(dirname "$0")/window-capture.m
cache=${XDG_CACHE_HOME:-$HOME/.cache}/hammerspoon
mkdir -p "$cache"
key=$(/usr/bin/shasum -a 256 < "$source")
binary=$cache/rift-window-capture-${key%% *}
if [ ! -x "$binary" ]; then
    tmp=$(mktemp "$cache/rift-window-capture.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    /usr/bin/xcrun clang -x objective-c -fobjc-arc -O2 -framework AppKit -framework ImageIO \
        -framework ScreenCaptureKit "$source" -o "$tmp"
    mv -f "$tmp" "$binary"
fi
exec "$binary"
