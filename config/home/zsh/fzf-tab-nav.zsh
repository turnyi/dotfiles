# fzf-tab compares its fzf-command against the literal name "ftb-tmux-popup" to
# decide whether to manage cursor/height itself, so the wrapper must keep that
# name and delegate to a renamed copy of the original.
if (( ! $+functions[_ftb_tmux_popup_orig] )); then
  autoload +X -Uz ftb-tmux-popup
  functions -c ftb-tmux-popup _ftb_tmux_popup_orig
fi

# Upstream auto-accepts a lone candidate while drilling, which jumps a one-item
# folder straight to the next argument; route that case through fzf instead.
if [[ "${functions[-ftb-complete]}" == *'case $#_ftb_complist in'* ]]; then
  functions[-ftb-complete]="${functions[-ftb-complete]/'case $#_ftb_complist in'/case \$(( _ftb_continue_last && \$#_ftb_complist == 1 ? 2 : \$#_ftb_complist )) in}"
fi

FZF_TAB_NAV_UP_FLAG="${TMPDIR:-/tmp}/fzf-tab-nav-up-$$"

ftb-tmux-popup() {
  local -a args=()
  local arg
  for arg in "$@"; do
    [[ "$arg" == --expect=* ]] && arg="$arg,right,left"
    args+=("$arg")
  done

  local output ret=0
  output=$(_ftb_tmux_popup_orig "${args[@]}") || ret=$?
  local -a lines=("${(@f)output}")

  case "${lines[2]-}" in
    left)
      : >| "$FZF_TAB_NAV_UP_FLAG"
      return 130
      ;;
    right) lines[2]="tab" ;;
  esac

  print -rl -- "${lines[@]}"
  return $ret
}

fzf-tab-nav-parent() {
  setopt localoptions extendedglob
  local word="$1"
  if [[ "$word" == / ]]; then
    print -r -- /
    return
  fi
  if [[ -z "$word" || "$word" == (../)# ]]; then
    print -r -- "$word../"
    return
  fi
  local trimmed="${word%/}"
  [[ "$trimmed" == */* ]] || return
  local parent="${trimmed%/*}/"
  print -r -- "$parent"
}

fzf-tab-nav() {
  while true; do
    rm -f "$FZF_TAB_NAV_UP_FLAG"
    zle fzf-tab-complete
    [[ -e "$FZF_TAB_NAV_UP_FLAG" ]] || break
    rm -f "$FZF_TAB_NAV_UP_FLAG"

    local word=""
    if [[ -n "$LBUFFER" && "$LBUFFER" != *[^\\]' ' && "$LBUFFER" != ' ' ]]; then
      word="${${(z)LBUFFER}[-1]}"
    fi
    LBUFFER="${LBUFFER[1,$(( ${#LBUFFER} - ${#word} ))]}$(fzf-tab-nav-parent "$word")"
    zle reset-prompt
  done
}

zle -N fzf-tab-nav
bindkey -M viins '^I' fzf-tab-nav
bindkey -M emacs '^I' fzf-tab-nav
