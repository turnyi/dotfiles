#!/usr/bin/env bash
set -uo pipefail

target="${1:-}"
[[ -n "$target" && -e "$target" ]] || exit 0

COLS="${FZF_PREVIEW_COLUMNS:-80}"
LINES_AVAIL="${FZF_PREVIEW_LINES:-40}"
DIM=$'\e[38;5;245m'
ACCENT=$'\e[1;38;2;88;166;255m'
RESET=$'\e[0m'

relative_age() {
  local delta=$(( $(date +%s) - $1 ))
  if (( delta < 60 )); then echo "just now"
  elif (( delta < 3600 )); then echo "$(( delta / 60 ))m ago"
  elif (( delta < 86400 )); then echo "$(( delta / 3600 ))h ago"
  elif (( delta < 2592000 )); then echo "$(( delta / 86400 ))d ago"
  elif (( delta < 31536000 )); then echo "$(( delta / 2592000 ))mo ago"
  else echo "$(( delta / 31536000 ))y ago"
  fi
}

header() {
  local mtime size kind
  mtime=$(stat -L -c %Y "$target")
  if [[ -d "$target" ]]; then
    size="$(find -L "$target" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l) items"
  else
    size=$(stat -L -c %s "$target" | numfmt --to=iec --suffix=B)
  fi
  kind=$(file -Lb "$target" | cut -c1-$(( COLS - 4 )))
  printf "%s%s%s\n" "$ACCENT" "$(basename "$target")" "$RESET"
  printf "%s󰃰 %s  ·  %s  ·  󰋊 %s%s\n" "$DIM" "$(relative_age "$mtime")" "$(date -d "@$mtime" "+%Y-%m-%d %H:%M")" "$size" "$RESET"
  printf "%s%s%s\n" "$DIM" "$kind" "$RESET"
  local rule
  printf -v rule "%*s" "$COLS" ""
  printf "%s%s%s\n" "$DIM" "${rule// /─}" "$RESET"
}

image() {
  chafa --format=symbols --animate=off --size="${COLS}x$(( LINES_AVAIL - 5 ))" "$1" 2>/dev/null
}

header

if [[ -d "$target" ]]; then
  eza -l --sort=age --icons=always --color=always --no-permissions --no-user --time-style=relative \
    "$target" 2>/dev/null | head -n "$LINES_AVAIL"
  exit 0
fi

mime=$(file -Lb --mime-type "$target")
case "$mime" in
  image/svg+xml) bat --color=always --style=plain --line-range=:200 "$target" ;;
  image/*) image "$target" ;;
  video/*)
    thumb="${XDG_RUNTIME_DIR:-/tmp}/fzf-preview-$(stat -L -c %i "$target").jpg"
    [[ -s "$thumb" ]] || ffmpegthumbnailer -i "$target" -o "$thumb" -s 512 -q 5 2>/dev/null
    image "$thumb"
    ;;
  application/pdf) pdftotext -l 3 "$target" - 2>/dev/null | head -n "$LINES_AVAIL" ;;
  application/zip | application/java-archive) unzip -l "$target" 2>/dev/null | head -n "$LINES_AVAIL" ;;
  application/x-tar | application/gzip | application/x-xz | application/x-bzip2 | application/zstd)
    tar -tvf "$target" 2>/dev/null | head -n "$LINES_AVAIL"
    ;;
  application/json) jq -C . "$target" 2>/dev/null | head -n "$LINES_AVAIL" ;;
  *)
    [[ "$(file -Lb --mime-encoding "$target")" == "binary" ]] && exit 0
    bat --color=always --style=numbers --line-range=:300 "$target" 2>/dev/null
    ;;
esac
