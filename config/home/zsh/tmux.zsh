sync-tmux-env() {
  [[ -n "$TMUX" ]] || return 0
  eval "$(tmux show-environment -s 2>/dev/null)"
}
autoload -U add-zsh-hook
add-zsh-hook precmd sync-tmux-env

if [[ $OSTYPE == darwin* && -o interactive && -t 0 && -z $TMUX && -n $KITTY_WINDOW_ID ]]; then
  "$HOME/scripts/tmux-hop.sh" --loop
fi
