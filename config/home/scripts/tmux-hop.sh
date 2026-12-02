#!/usr/bin/env bash
# Rex-style quick switcher for local tmux sessions and the tmux sessions on
# remote hosts: a small numbered list, a digit jumps straight to that row.
#
#   cmd+k (kitty, macOS) / ctrl+shift+k (kitty, Linux) / C-s / prefix s
#     1-9      switch to that row
#     type     filter; enter picks the highlighted row
#     a name that matches nothing + enter creates a local session
#   󰍹 local sessions switch the client; 󰒋 host sessions open (or refocus) a
#   local window running `ssh -t host tmux new -A -s NAME`.
#
# Hosts come from the @remote_hosts tmux option (space separated ssh aliases,
# set per OS in .tmux.conf). A fresh ssh to a tailnet host takes seconds, so
# the list opens instantly from the last fetch cached per host, then swaps in
# a fresh one (reload-sync keeps the old rows until it lands). ssh runs
# through a persistent ControlMaster, so after the first fetch a refresh
# costs about half a second. An unreachable host drops out of the list; a
# reachable one with no tmux server offers "main (new)".
#
# Remote windows are tagged @remote_host / @remote_target. .tmux.conf reads
# those to drop the outer prefix while such a window is focused, so C-a and
# the C-hjkl / popup keys reach the remote tmux as if you were sitting on it;
# the switcher keys stay with the outer tmux and are the way back.
set -euo pipefail

ICON_LOCAL="󰍹"
ICON_REMOTE="󰒋"
SEP=$'\t'
CACHE_DIR="${TMPDIR:-/tmp}/tmux-hop"
# Socket paths max out near 104 bytes and macOS's $TMPDIR is long, so the
# ControlMaster socket lives in a short per-user dir under /tmp.
SOCK_DIR="/tmp/tmux-hop-$(id -u)"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=3 -o ControlMaster=auto
  -o "ControlPath=$SOCK_DIR/%C" -o ControlPersist=30m)
# Non-interactive ssh shells skip the login PATH, so add the usual tmux homes.
REMOTE_PATH='PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"'
MAX_ROWS=12

remote_hosts() {
  tmux show -gv @remote_hosts 2>/dev/null || true
}

# Cache file per host: one "name:windows:attached" line per session, or empty
# when the host answers but runs no tmux. A missing file means unreachable.
fetch_remote() {
  local host="$1" out rc=0
  out=$(ssh "${SSH_OPTS[@]}" "$host" \
    "$REMOTE_PATH tmux list-sessions -F '#{session_name}:#{session_windows}:#{?session_attached,attached,}'" \
    2>/dev/null) || rc=$?
  # 255 is ssh's own failure: host down or auth refused.
  if ((rc == 255)); then
    rm -f "$CACHE_DIR/$host"
    return 0
  fi
  printf '%s\n' "$out" >"$CACHE_DIR/$host.$$"
  mv -f "$CACHE_DIR/$host.$$" "$CACHE_DIR/$host"
}

fetch_all() {
  local host
  for host in $(remote_hosts); do
    fetch_remote "$host" &
  done
  wait
}

# Rows are key, session, icon, label, windows (or "new"), attached, current,
# tab separated; key is "local" or the host alias.
row() {
  local IFS=$SEP
  printf '%s\n' "$*"
}

rows() {
  local current host name wins att
  current=$(tmux display -p '#{session_name}')
  while IFS=$SEP read -r name wins att; do
    row local "$name" "$ICON_LOCAL" "$name" "$wins" "$att" "$([ "$name" = "$current" ] && echo 1)"
  done < <(tmux list-sessions -F "#{session_name}${SEP}#{session_windows}${SEP}#{?session_attached,attached,}")
  for host in $(remote_hosts); do
    [ -f "$CACHE_DIR/$host" ] || continue
    if ! grep -q . "$CACHE_DIR/$host"; then
      row "$host" main "$ICON_REMOTE" "$host/main" new "" ""
      continue
    fi
    while IFS=: read -r name wins att; do
      [ -n "$name" ] && row "$host" "$name" "$ICON_REMOTE" "$host/$name" "$wins" "$att" ""
    done <"$CACHE_DIR/$host"
  done
}

# Turn rows into "key<TAB>session<TAB>coloured line" with a 1-9 number.
render() {
  awk -F "$SEP" -v OFS="$SEP" '
    {
      n++
      num = n <= 9 ? n : " "
      icon_col = $1 == "local" ? "\033[34m" : "\033[35m"
      meta = $5 == "new" ? "new" : $5 " win" ($6 == "attached" ? "  attached" : "")
      # Pad before styling: awk widths count bytes, escapes included.
      name = sprintf("%-22s", $4)
      if ($7 == "1") name = "\033[1m" name "\033[22m"
      cur = $7 == "1" ? "\033[32m●\033[0m" : " "
      printf "%s%s%s%s \033[1;33m%s\033[0m  %s%s\033[0m  %s %s \033[90m%s\033[0m\n",
        $1, OFS, $2, OFS, num, icon_col, $3, cur, name, meta
    }'
}

list() {
  rows | render
}

open_remote() {
  local host="$1" name="$2" target="$1/$2" win cmd
  # Reuse the window already attached to that remote session, wherever it is.
  win=$(tmux list-windows -a -F "#{window_id}${SEP}#{@remote_target}" |
    awk -F "$SEP" -v t="$target" '$2 == t { print $1; exit }')
  if [ -n "$win" ]; then
    tmux switch-client -t "$win" \; select-window -t "$win"
    return
  fi
  printf -v cmd 'ssh -t %q %q' "$host" "$REMOTE_PATH exec tmux new-session -A -s $(printf '%q' "$name")"
  # Created detached and selected after tagging, so the session-window-changed
  # hook in .tmux.conf already sees @remote_host and drops the outer prefix.
  win=$(tmux new-window -d -P -F '#{window_id}' -n "$target" "$cmd")
  tmux set -w -t "$win" @remote_host "$host" \; set -w -t "$win" @remote_target "$target" \
    \; set -w -t "$win" automatic-rename off \; select-window -t "$win"
}

pick() {
  local out query key name binds=() i
  for i in 1 2 3 4 5 6 7 8 9; do
    binds+=(--bind "$i:pos($i)+accept")
  done
  out=$(list | fzf --ansi --delimiter "$SEP" --with-nth 3 --print-query \
    --reverse --no-info --no-sort --no-scrollbar --pointer "▌" --prompt "  " \
    --color "pointer:blue,prompt:blue,hl:yellow,hl+:yellow,bg+:-1,gutter:-1" \
    --header-first --header $'\033[90m1-9 jump · type to filter · enter on a new name creates it\033[0m' \
    "${binds[@]}" \
    --bind "start:reload-sync($0 --fresh)") || true
  query=$(sed -n 1p <<<"$out")
  key=$(sed -n 2p <<<"$out" | cut -f1)
  name=$(sed -n 2p <<<"$out" | cut -f2)
  if [ -z "$key" ]; then
    [ -n "$query" ] || return 0
    tmux new-session -d -s "$query" -c "$HOME" 2>/dev/null || true
    tmux switch-client -t "=$query"
  elif [ "$key" = local ]; then
    tmux switch-client -t "=$name"
  else
    open_remote "$key" "$name"
  fi
}

mkdir -p "$CACHE_DIR"
[ -d "$SOCK_DIR" ] || mkdir -m 700 "$SOCK_DIR"
case "${1:-}" in
  --pick) pick ;;
  --list) list ;;
  --fresh)
    fetch_all
    list
    ;;
  --open) open_remote "$2" "$3" ;;
  *)
    # Size the popup to the list: rows + prompt + header + border.
    n=$(rows | wc -l)
    ((n > MAX_ROWS)) && n=$MAX_ROWS
    tmux display-popup -E -w 64 -h $((n + 5)) -b rounded -S "fg=brightblack" \
      -T " #[fg=blue]sessions " "$0 --pick"
    ;;
esac
