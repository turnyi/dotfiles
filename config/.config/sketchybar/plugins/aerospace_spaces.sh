#!/usr/bin/env bash
# Redraws every workspace pill in one pass. AeroSpace answers CLI queries on
# the same thread that lays out windows, so this asks it exactly twice per
# refresh (all windows, all workspaces) instead of three times per workspace;
# the per-workspace version queued 27 queries behind every workspace switch.
DELAY="${1:-0}"

[ "$DELAY" != "0" ] && sleep "$DELAY"

# Icon slots per workspace. Keep in sync with MAX_APPS in items/spaces.lua.
MAX_APPS=6

WINDOWS=$(aerospace list-windows --all --format '%{workspace}|%{app-bundle-id}' 2>/dev/null)
# Which monitor each workspace is pinned to (see [workspace-to-monitor-force-
# assignment] in ~/.aerospace.toml) and which one is focused.
WORKSPACES=$(aerospace list-workspaces --monitor all \
  --format '%{workspace}|%{monitor-id}|%{workspace-is-focused}' 2>/dev/null)

# Catppuccin Macchiato. Each workspace is a pill styled like the widgets on
# the right (BG1 fill, BG2 rim, see colors.lua); the focused one swaps its rim
# for the accent and takes a faint wash of it.
#
# The number is tinted by which monitor the workspace lives on, so a glance
# tells you which screen alt-N will jump to. The icons are the apps' own, so
# they keep their colours on and off the chip.
#
# Empty workspaces are hidden outright rather than dimmed. The exception is an
# empty workspace you are focused on: it has to stay visible or the bar would
# show no current workspace at all.
BG1=0x14181926
BG2=0x33494d64

ARGS=()

render_workspace() {
  local ws="$1" monitor="$2" focused="$3"

  # One icon per app, in window order. SketchyBar draws the app's own icon
  # from its bundle ID ("app.<bundle id>"), so every installed app, Chrome web
  # apps included, gets its real icon without a mapping table.
  local apps=() line bundle
  while IFS= read -r line; do
    [ "${line%%|*}" = "$ws" ] || continue
    bundle="${line#*|}"
    [ -n "$bundle" ] || continue
    [[ " ${apps[*]} " == *" $bundle "* ]] && continue
    apps+=("$bundle")
  done <<<"$WINDOWS"

  local accent
  case "$monitor" in
    1) accent=0xffb7bdf8 ;; # lavender  -> built-in
    2) accent=0xff8bd5ca ;; # teal      -> secondary
    3) accent=0xfff5bde6 ;; # pink      -> third, if one ever appears
    *) accent=0xffb7bdf8 ;;
  esac

  local count=${#apps[@]} k pad
  for ((k = 1; k <= MAX_APPS; k++)); do
    if [ "$k" -le "$count" ]; then
      pad=1
      [ "$k" -eq "$count" ] && pad=8
      ARGS+=(--set "space.$ws.app.$k" drawing=on
        background.image="app.${apps[$((k - 1))]}" padding_right=$pad)
    else
      ARGS+=(--set "space.$ws.app.$k" drawing=off)
    fi
  done

  # With no icons the number closes the chip itself.
  local num_pad=4
  [ "$count" -eq 0 ] && num_pad=10

  if [ "$focused" = "true" ]; then
    ARGS+=(--set "space.$ws" drawing=on icon.color=$accent icon.padding_right=$num_pad
      --set "space.$ws.chip" background.color="0x1a${accent:4}" background.border_color="0x80${accent:4}"
      --set "space.$ws.gap" drawing=on)
  elif [ "$count" -gt 0 ]; then
    ARGS+=(--set "space.$ws" drawing=on icon.color=$accent icon.padding_right=$num_pad
      --set "space.$ws.chip" background.color=$BG1 background.border_color=$BG2
      --set "space.$ws.gap" drawing=on)
  else
    ARGS+=(--set "space.$ws" drawing=off --set "space.$ws.gap" drawing=off)
  fi
}

while IFS='|' read -r ws monitor focused; do
  case "$ws" in [1-9]) render_workspace "$ws" "$monitor" "$focused" ;; esac
done <<<"$WORKSPACES"

[ ${#ARGS[@]} -gt 0 ] && sketchybar "${ARGS[@]}"
