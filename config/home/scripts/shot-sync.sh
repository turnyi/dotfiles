#!/usr/bin/env bash
set -euo pipefail
PATH="/opt/homebrew/bin:$PATH"

HOSTS="${SHOT_SYNC_HOSTS:-centbox turny}"
DEST=".shots"
RETRY_SECONDS=30
STATE_DIR="$HOME/Library/Caches/shot-sync"
LOG="$STATE_DIR/shot-sync.log"

# A single long-lived osascript; spawning one per poll would cost a process every tick.
WATCH_PASTEBOARD='
ObjC.import("AppKit");
const board = $.NSPasteboard.generalPasteboard;
let seen = board.changeCount;
for (;;) {
  delay(0.3);
  if (board.changeCount === seen) continue;
  seen = board.changeCount;
  const types = ObjC.deepUnwrap(board.types) || [];
  if (types.includes("public.png") || types.includes("public.tiff")) console.log("image");
}'

log() {
  printf "%s %s\n" "$(date "+%Y-%m-%d %H:%M:%S")" "$1" >>"$LOG"
}

capture() {
  local shot="$STATE_DIR/capture.png" sum host
  pngpaste "$shot" 2>/dev/null || return 0
  sum="$(shasum -a 256 "$shot" | cut -d " " -f 1)"
  [ "$sum" = "${LAST_SUM:-}" ] && return 0
  LAST_SUM="$sum"
  for host in $HOSTS; do
    cp "$shot" "$STATE_DIR/next-$host.png"
    mv "$STATE_DIR/next-$host.png" "$STATE_DIR/pending-$host.png"
  done
}

push() {
  local host="$1" pending="$STATE_DIR/pending-$1.png" sending="$STATE_DIR/sending-$1.png" name
  [ -s "$pending" ] || return 0
  mv "$pending" "$sending"
  name="mac-$(date -r "$sending" +%Y%m%d-%H%M%S).png"
  if ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 "$host" \
    "mkdir -p $DEST && cat >$DEST/$name && ln -sfn $name $DEST/latest.png" <"$sending" 2>/dev/null; then
    rm -f "$sending"
    log "$host <- $name"
  else
    mv -n "$sending" "$pending"
    rm -f "$sending"
  fi
}

sync_all() {
  local host
  for host in $HOSTS; do
    push "$host" &
  done
  wait
}

mkdir -p "$STATE_DIR"
osascript -l JavaScript -e "$WATCH_PASTEBOARD" 2>&1 >/dev/null | while true; do
  status=0
  read -r -t "$RETRY_SECONDS" _ || status=$?
  if [ "$status" -eq 0 ]; then
    capture
  elif [ "$status" -le 128 ]; then
    exit 1
  fi
  sync_all
done
