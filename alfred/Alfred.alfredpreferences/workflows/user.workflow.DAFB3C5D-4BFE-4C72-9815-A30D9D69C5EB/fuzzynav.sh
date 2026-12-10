#!/bin/bash
# Alfred Script Filter: fuzzy file navigation with fd + fzf.
#
# Usage: bash fuzzynav.sh <path-prefix> <query>
#   path-prefix   part of the path consumed by the keyword ("~", "/", or "")
#   query         what was typed after the keyword
#
# The typed path is split into the deepest existing folder (search root) and the
# remainder (fzf query). An empty remainder lists the folder; otherwise everything
# below the folder is ranked by `fzf --filter`.

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
unset FZF_DEFAULT_OPTS FZF_DEFAULT_OPTS_FILE

depth="${max_depth:-6}"
limit="${max_results:-50}"

path_prefix="$1"
input="$path_prefix$2"

message() {
  jq -n --arg title "$1" --arg subtitle "$2" \
    '{items: [{title: $title, subtitle: $subtitle, valid: false}]}'
}

for cmd in fd fzf jq; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf '{"items":[{"title":"%s not found","subtitle":"Install it or fix PATH in fuzzynav.sh","valid":false}]}\n' "$cmd"
    exit 0
  fi
done

# Paths that are neither absolute nor home-relative are searched from home.
case "$input" in
  "~" | "") input="~/" ;;
  "~/"* | /*) ;;
  *) input="~/$input" ;;
esac

# Split at the last "/": folder part and query part.
dir_part="${input%/*}/"
query="${input##*/}"

# Walk up until the folder exists, moving unmatched segments into the query.
expand() {
  case "$1" in
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}
while [ ! -d "$(expand "$dir_part")" ]; do
  trimmed="${dir_part%/}"
  segment="${trimmed##*/}"
  dir_part="${trimmed%/*}/"
  query="$segment/$query"
done

base_abs="$(expand "$dir_part")"
base_abs="${base_abs%/}/"

fd_args=(--base-directory "$base_abs" --color never)
case "$query" in
  .* | */.*) fd_args+=(--hidden) ;;
esac

# Exclude folders listed in ignore.txt that lie below the search root. Each one
# becomes a root-anchored fd glob, with glob metacharacters escaped.
ignore_file="$(dirname "$0")/ignore.txt"
if [ -f "$ignore_file" ]; then
  while IFS= read -r entry || [ -n "$entry" ]; do
    entry="$(printf '%s' "$entry" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    case "$entry" in "" | "#"*) continue ;; esac
    [ "$entry" = "~" ] && entry="~/"
    entry="$(expand "$entry")"
    entry="${entry%/}"
    case "$entry" in
      "${base_abs}"?*) ;;
      *) continue ;;
    esac
    rel="$(printf '%s' "${entry#"$base_abs"}" | sed 's/[][*?{}\\]/\\&/g')"
    fd_args+=(--exclude "/$rel")
  done <"$ignore_file"
fi

# fd marks folders with a trailing "/"; strip it so fzf's path scheme scores the
# folder name as the basename, and re-add it afterwards for the (few) kept results.
if [ -z "$query" ]; then
  results="$(fd "${fd_args[@]}" --max-depth 1 . 2>/dev/null | sed 's#/$##' | sort -f)"
else
  if [ "$base_abs" = "$HOME/" ]; then
    fd_args+=(--exclude /Library)
  elif [ "$base_abs" = "/" ]; then
    fd_args+=(--exclude /System --exclude /Library --exclude /private
      --exclude /Volumes --exclude /dev --exclude /cores --exclude '/Users/*/Library')
  fi
  results="$(fd "${fd_args[@]}" --max-depth "$depth" . 2>/dev/null | sed 's#/$##' |
    fzf --filter "$query" --scheme=path | head -n "$limit")"
fi
results="$(printf '%s\n' "$results" | while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  if [ -d "$base_abs$rel" ]; then printf '%s/\n' "$rel"; else printf '%s\n' "$rel"; fi
done)"

if [ -z "$results" ]; then
  if [ -z "$query" ]; then
    message "No visible items" "$dir_part (type . to show hidden files)"
  else
    message "No matches for \"$query\"" "in $dir_part (depth $depth)"
  fi
  exit 0
fi

# Alfred retains the keyword; autocomplete replaces only its argument.
printf '%s\n' "$results" | jq -R -n \
  --arg base_abs "$base_abs" \
  --arg base_disp "$dir_part" \
  --arg prefix "$path_prefix" '
  {items: [inputs | select(length > 0) |
    (endswith("/")) as $isdir |
    rtrimstr("/") as $rel |
    ($base_abs + $rel) as $abs |
    ($base_disp + $rel) as $disp |
    {
      title: (if $isdir then $rel + "/" else $rel end),
      subtitle: $disp,
      type: "file:skipcheck",
      arg: $abs,
      icon: {type: "fileicon", path: $abs},
      quicklookurl: $abs,
      autocomplete: (($disp | ltrimstr($prefix)) + (if $isdir then "/" else "" end)),
      valid: ($isdir | not),
      text: {copy: $abs, largetype: $abs},
      mods: {
        cmd: {valid: true, arg: $abs, subtitle: "Reveal in Finder"},
        alt: {valid: true, arg: $abs, subtitle: "Open"}
      }
    }
  ]}'
