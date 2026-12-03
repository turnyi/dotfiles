#!/usr/bin/env bash
# Rex-style quick switcher for local tmux sessions and the tmux sessions on
# remote hosts: a small numbered list, a digit jumps straight to that row.
#
#   cmd+k (kitty, macOS) / ctrl+shift+k (kitty, Linux) / C-s / prefix s
#     1-9      switch to that row
#     type     filter; enter picks the highlighted row
#     a name that matches nothing + enter creates a local session
#
# Never nests tmux. On macOS each kitty shell runs `tmux-hop.sh --loop`, which
# owns the terminal: it attaches the local tmux, and picking a remote session
# detaches that client so the loop can run `ssh -t host tmux new -A -s NAME`
# in its place. When the remote client detaches (prefix d, or the switcher
# keys there, which detach a client the loop started) the loop shows the same
# list outside tmux; esc there goes back to the last local session.
#
# Hosts come from the @remote_hosts tmux option (space separated ssh aliases,
# set per OS in .tmux.conf). A fresh ssh to a tailnet host takes seconds, so
# the list opens instantly from the last fetch cached per host, then swaps in
# a fresh one (reload-sync keeps the old rows until it lands). ssh runs
# through a persistent ControlMaster, so after the first fetch a refresh, and
# a hop, costs about half a second. An unreachable host drops out of the list;
# a reachable one with no tmux server offers "main (new)".
set -euo pipefail

ICON_LOCAL="󰍹"
ICON_REMOTE="󰒋"
SEP=$'\t'
CACHE_DIR="${TMPDIR:-/tmp}/tmux-hop"
LOOP_DIR="$CACHE_DIR/loop"
# Socket paths max out near 104 bytes and macOS's $TMPDIR is long, so the
# ControlMaster socket lives in a short per-user dir under /tmp.
SOCK_DIR="/tmp/tmux-hop-$(id -u)"
SSH_MUX=(-o ControlMaster=auto -o "ControlPath=$SOCK_DIR/%C" -o ControlPersist=30m)
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=3 "${SSH_MUX[@]}")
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
  current=""
  [ -z "${TMUX:-}" ] || current=$(tmux display -p '#{session_name}')
  while IFS=$SEP read -r name wins att; do
    row local "$name" "$ICON_LOCAL" "$name" "$wins" "$att" "$([ "$name" = "$current" ] && echo 1)"
  done < <(tmux list-sessions -F "#{session_name}${SEP}#{session_windows}${SEP}#{?session_attached,attached,}" 2>/dev/null)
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

# Prints "key<TAB>session" for the picked row, "local<TAB>query" for a new
# name, nothing on esc.
choose() {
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
  if [ -n "$key" ]; then
    printf '%s%s%s\n' "$key" "$SEP" "$name"
  elif [ -n "$query" ]; then
    printf 'local%s%s\n' "$SEP" "$query"
  fi
}

# A file named after a tty marks a client the loop owns; its .target tells the
# loop where to go once that client detaches.
loop_file() {
  printf '%s/%s' "$LOOP_DIR" "$(basename "$1")"
}

pick() {
  local client="$1" picked key name
  picked=$(choose)
  [ -n "$picked" ] || return 0
  IFS=$SEP read -r key name <<<"$picked"
  if [ "$key" = local ]; then
    tmux has-session -t "=$name" 2>/dev/null || tmux new-session -d -s "$name" -c "$HOME"
    tmux switch-client -c "$client" -t "=$name"
    return
  fi
  if [ ! -f "$(loop_file "$client")" ]; then
    tmux display-message -c "$client" "tmux-hop: remote sessions need a kitty shell running tmux-hop.sh --loop"
    return
  fi
  printf '%s\n%s\n' "$picked" "$(tmux display -p -c "$client" '#{session_name}')" \
    >"$(loop_file "$client").target"
  tmux detach-client -t "$client"
}

# A client the Mac loop started over ssh carries TMUX_HOP=1; for it the
# switcher keys hand control back to the loop instead of opening a list.
hop_client() {
  local pid
  pid=$(tmux display -p '#{client_pid}')
  [ -r "/proc/$pid/environ" ] && tr '\0' '\n' <"/proc/$pid/environ" | grep -qx 'TMUX_HOP=1'
}

attach_local() {
  if [ -n "$1" ]; then
    tmux new-session -A -s "$1" || true
  else
    tmux new-session || true
  fi
}

attach_remote() {
  ssh -t "${SSH_MUX[@]}" "$1" \
    "TMUX_HOP=1 $REMOTE_PATH exec tmux new-session -A -s $(printf '%q' "$2")" || true
}

loop() {
  local file key="local" name="" home="" picked
  file=$(loop_file "$(tty)")
  : >"$file"
  trap 'rm -f "$file" "$file.target"' EXIT
  trap 'exit 129' HUP
  while :; do
    if [ "$key" = local ]; then
      attach_local "$name"
    else
      attach_remote "$key" "$name"
    fi
    if [ -f "$file.target" ]; then
      IFS=$SEP read -r key name <"$file.target"
      home=$(sed -n 2p "$file.target")
      rm -f "$file.target"
      continue
    fi
    if [ "$key" = local ]; then
      tmux has-session 2>/dev/null || return 0
      home=""
    fi
    picked=$(choose)
    if [ -n "$picked" ]; then
      IFS=$SEP read -r key name <<<"$picked"
    else
      key=local
      name=${home:-$(tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1)}
    fi
  done
}

mkdir -p "$CACHE_DIR" "$LOOP_DIR"
[ -d "$SOCK_DIR" ] || mkdir -m 700 "$SOCK_DIR"
case "${1:-}" in
  --pick) pick "$2" ;;
  --list) list ;;
  --fresh)
    fetch_all
    list
    ;;
  --loop) loop ;;
  *)
    if hop_client; then
      tmux detach-client
      exit 0
    fi
    client=$(tmux display -p '#{client_tty}')
    # Size the popup to the list: rows + prompt + header + border.
    n=$(rows | wc -l)
    ((n > MAX_ROWS)) && n=$MAX_ROWS
    tmux display-popup -c "$client" -E -w 64 -h $((n + 5)) -b rounded -S "fg=brightblack" \
      -T " #[fg=blue]sessions " "$0 --pick $client"
    ;;
esac
