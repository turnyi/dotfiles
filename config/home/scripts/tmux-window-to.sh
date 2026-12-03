#!/usr/bin/env bash
set -euo pipefail

mode=$1
target=$2
current=$(tmux display-message -p '#I')
panes=$(tmux display-message -p '#{window_panes}')
dir=$(tmux display-message -p '#{pane_current_path}')

window_exists() {
  tmux list-windows -F '#I' | grep -qx "$target"
}

case $mode in
  go)
    if window_exists; then
      tmux select-window -t ":$target"
    else
      tmux new-window -t ":$target" -c "$dir"
    fi
    ;;
  move)
    [ "$current" = "$target" ] && exit 0
    if window_exists; then
      tmux join-pane -h -t ":$target"
      tmux select-window -t ":$target"
    elif [ "$panes" -eq 1 ]; then
      tmux move-window -t ":$target"
    else
      tmux break-pane -t ":$target"
    fi
    ;;
esac
