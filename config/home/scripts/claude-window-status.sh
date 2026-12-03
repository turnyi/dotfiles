#!/usr/bin/env bash
# claude-window-status.sh
# Stamp every tmux window with a @claude_marks option: one compact marker per
# pane, rendered in the window tab by window-status-format in .tmux.conf, so you
# can see at a glance across the tabs which windows want your attention.
#
# Wired into status-left as an empty #() job, so it runs once per status
# refresh for the whole server (one list-panes, one batched tmux set) instead
# of once per window. New windows pick up their marks on the next refresh.
#
# Every state has its own glyph, so none depends on colour alone.
# Claude panes (Nerd Font glyphs):
#   󰍡 magenta  agent asked you a question and is waiting on the answer
#   󰌾 red      agent is blocked on a permission prompt
#   󰑮 cyan     agent is working
#   󰄬 green    agent finished since you last looked at the window
#   󰄬 dim      agent finished and you have seen it (or no hook state)
# Preferred source is the @claude_state pane option, stamped by
# claude-hook-state.sh from Claude Code's own hooks — the only way to see the
# attention states, since a pane waiting on an answer is indistinguishable from
# a finished one from the outside. Panes started before the hooks existed have
# no option set and fall back to the inference below: Claude Code sets each
# pane's title to "<glyph> <summary>", where the leading glyph is a Braille
# spinner (U+2800-U+28FF) while it is WORKING and "✳" once it is IDLE.
#
# Ordinary panes:
#   󰐊 yellow    a command is running
#   󰌾 red bold  a command is blocked reading the terminal (sudo password, [Y/n])
#   󰘳 dim       shell prompt, nothing running
#
# "Seen" is the window's @seen_at stamp, refreshed here whenever the window is
# the current one of a session with a focused client (focus-events is on, so
# a terminal behind another app does not count); a done state whose
# @claude_state_since is newer than that is unseen. Windows holding an asking,
# blocked or unseen-done pane also get @claude_attn=1, and windows with a
# working agent @claude_work=1, which the tab format reads when it collapses
# quiet windows in a crowded list.
# The foreground process is found via the shell's tpgid (field 8 of
# /proc/PID/stat, after the comm field which may itself contain spaces and
# parens). A process parked in wait_woken with stdin on the pane's own tty is
# blocked on a terminal read; anything else running is just busy. A shell
# builtin `read` is indistinguishable from a prompt this way and reads as idle.
#
# The per-pane path stays fork-free: /proc reads through $(<file) only. On
# macOS there is no /proc, so ordinary panes only get the running / idle split
# from #{pane_current_command} and Claude panes rely on @claude_state + title.

# tmux before 3.5 prints control characters in -F output as octal text, so the
# \x1f field separator arrives as the four characters \037.
unescape_us() { sed 's/\\037/\x1f/g'; }

set -u

ASKING=$' #[fg=magenta]\U000f0361#[fg=default]'
BLOCKED=$' #[fg=red]\U000f033e#[fg=default]'
WORKING=$' #[fg=cyan]\U000f046e#[fg=default]'
DONE=$' #[fg=green]\U000f012c#[fg=default]'
DONE_SEEN=$' #[fg=brightblack]\U000f012c#[fg=default]'
RUNNING=$' #[fg=yellow]\U000f040a#[fg=default]'
PROMPT=$' #[fg=red,bold]\U000f033e#[nobold,fg=default]'
IDLE=$' #[fg=brightblack]\U000f0633#[fg=default]'

HAS_PROC=""
[ -d /proc/self ] && HAS_PROC=1

first_child() {
  local kids
  kids=$(<"/proc/$1/task/$1/children") 2>/dev/null || return 1
  printf '%s' "${kids%% *}"
}

# These set $mark rather than print it: calling them through $(…) would fork
# a subshell per pane.

# A Claude pane with no hook state: busy while its persistent tool shell has
# children of its own (a tool call is running), or while the title spinner runs.
claude_inferred() {
  local pid="$1" title="$2" cur="$1" comm shpid kids code
  if [ -n "$HAS_PROC" ]; then
    # Walk the login-shell chain (bash -> zsh -> claude) down to claude itself.
    for _ in 1 2 3 4; do
      comm=$(<"/proc/$cur/comm") 2>/dev/null || break
      [ "$comm" = claude ] && break
      cur=$(first_child "$cur") || break
      [ -n "$cur" ] || break
    done
    if [ "${comm:-}" = claude ]; then
      kids=$(<"/proc/$cur/task/$cur/children") 2>/dev/null || kids=""
      for shpid in $kids; do
        if [ -n "$(<"/proc/$shpid/task/$shpid/children")" ] 2>/dev/null; then
          mark=$WORKING
          return
        fi
      done
    fi
  fi
  printf -v code '%d' "'${title:0:1}" 2>/dev/null || code=0
  if ((code >= 0x2800 && code <= 0x28ff)); then
    mark=$WORKING
  else
    mark=$DONE_SEEN
  fi
}

plain_pane() {
  local cmd="$1" pid="$2" tty="$3" paneid="$4" stat tpgid fgcomm wchan fd0 tail2
  # An ssh session is always "running"; a permanent dot on it is just noise.
  if [ "$cmd" = ssh ]; then
    mark=""
    return
  fi
  # No /proc (macOS): tmux's own foreground command is the only cheap signal.
  if [ -z "$HAS_PROC" ] || [ ! -r "/proc/$pid/stat" ]; then
    case "$cmd" in
      bash | zsh | fish | sh | dash | ksh | login | "") mark=$IDLE ;;
      *) mark=$RUNNING ;;
    esac
    return
  fi

  stat=$(<"/proc/$pid/stat")
  # shellcheck disable=SC2086 # split the stat fields on purpose
  set -- ${stat#*") "}
  tpgid=$6
  if ! [ "$tpgid" -gt 0 ] 2>/dev/null; then
    mark=$IDLE
    return
  fi

  fgcomm=$(<"/proc/$tpgid/comm") 2>/dev/null || fgcomm=""
  case "$fgcomm" in
    bash | zsh | fish | sh | dash | ksh | "")
      mark=$IDLE
      return
      ;;
  esac

  wchan=$(<"/proc/$tpgid/wchan") 2>/dev/null || wchan=""
  fd0=$(readlink "/proc/$tpgid/fd/0" 2>/dev/null)

  # An unreadable process reports wchan as the literal "0", not an empty
  # string, so both spellings mean "we cannot see inside this one".
  if [ -z "$wchan" ] || [ "$wchan" = 0 ]; then
    # setuid or root-owned (sudo, pacman, passwd): wchan and fd/0 are both
    # unreadable, so fall back to what the pane is showing. Only reached for
    # those, so the extra tmux call stays off the common path.
    tail2=$(tmux capture-pane -p -t "$paneid" -S -2 2>/dev/null | tr -d '\r' | grep -v '^[[:space:]]*$' | tail -1)
    case "$tail2" in
      *[Pp]assword* | *[Pp]assphrase* | *"[Y/n]"* | *"[y/N]"* | *"(y/n)"* | *"(Y/n)"* | *"[Y/n/?]"* | *"Proceed"* | *"proceed"* | *"Enter a number"* | *"press ENTER"* | *"Press enter"*)
        mark=$PROMPT
        return
        ;;
    esac
    mark=$RUNNING
    return
  fi

  if [ "$wchan" = wait_woken ] && [ "$fd0" = "$tty" ]; then
    mark=$PROMPT
  else
    mark=$RUNNING
  fi
}

# list-panes -a groups panes by window, so marks accumulate until the window
# id changes; every window is then set in one batched tmux call. Fields are
# split on \x1f rather than tab: tab is IFS whitespace, so empty option fields
# would collapse into each other.
printf -v now '%(%s)T' -1
focused=" "
while read -r sid flags; do
  [[ ",$flags," == *,focused,* ]] && focused+="$sid "
done < <(tmux list-clients -F '#{session_id} #{client_flags}' 2>/dev/null)

args=()
cur="" acc="" attn="" work="" looking="" skip="" flushed=" "
flush() {
  [ -n "$cur" ] && [ -z "$skip" ] || return 0
  flushed+="$cur "
  ((${#args[@]})) && args+=(";")
  args+=(set-option -w -q -t "$cur" @claude_marks "$acc"
    ";" set-option -w -q -t "$cur" @claude_attn "$attn"
    ";" set-option -w -q -t "$cur" @claude_work "$work")
  [ -n "$looking" ] && args+=(";" set-option -w -q -t "$cur" @seen_at "$now")
  return 0
}
while IFS=$'\x1f' read -r win sid active seen cmd title pid tty paneid state since; do
  if [ "$win" != "$cur" ]; then
    flush
    cur=$win acc="" attn="" work="" looking="" skip=""
    # A window linked into several sessions is listed once per session.
    [[ $flushed == *" $win "* ]] && skip=1
    [ "$active" = 1 ] && [[ $focused == *" $sid "* ]] && looking=1
  fi
  [ -z "$skip" ] || continue
  if [ "$cmd" = claude ] || [ -n "$state" ]; then
    case "$state" in
      asking) mark=$ASKING ;;
      blocked) mark=$BLOCKED ;;
      working) mark=$WORKING ;;
      done)
        if [ -z "$looking" ] && ((${since:-0} > ${seen:-0})); then
          mark=$DONE
        else
          mark=$DONE_SEEN
        fi
        ;;
      *) claude_inferred "$pid" "$title" ;;
    esac
  else
    plain_pane "$cmd" "$pid" "$tty" "$paneid"
  fi
  case "$mark" in
    "$ASKING" | "$BLOCKED" | "$PROMPT" | "$DONE") attn=1 ;;
    "$WORKING") work=1 ;;
  esac
  acc+=$mark
done < <(tmux list-panes -a \
  -F $'#{window_id}\x1f#{session_id}\x1f#{window_active}\x1f#{@seen_at}\x1f#{pane_current_command}\x1f#{pane_title}\x1f#{pane_pid}\x1f#{pane_tty}\x1f#{pane_id}\x1f#{@claude_state}\x1f#{@claude_state_since}' 2>/dev/null | unescape_us)
flush

((${#args[@]})) || exit 0
tmux "${args[@]}" 2>/dev/null
