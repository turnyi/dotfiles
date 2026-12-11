#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-lib.sh
source "$SCRIPT_DIR/agent-lib.sh"

ASKING=$' #[fg=magenta]\U000f0361#[fg=default]'
BLOCKED=$' #[fg=red]\U000f033e#[fg=default]'
WORKING=$' #[fg=cyan]\U000f046e#[fg=default]'
DONE=$' #[fg=green]\U000f012c#[fg=default]'
DONE_SEEN=$' #[fg=brightblack]\U000f012c#[fg=default]'
RUNNING=$' #[fg=yellow]\U000f040a#[fg=default]'
PROMPT=$' #[fg=red,bold]\U000f033e#[nobold,fg=default]'
IDLE=$' #[fg=brightblack]\U000f0633#[fg=default]'

plain_pane() {
  local cmd="$1" pid="$2" tty="$3" paneid="$4" stat tpgid fgcomm wchan fd0 tail2
  if [ "$cmd" = ssh ]; then
    mark=""
    return
  fi
  if [ -z "$AGENT_HAS_PROC" ] || [ ! -r "/proc/$pid/stat" ]; then
    case "$cmd" in
      bash | zsh | fish | sh | dash | ksh | login | "") mark=$IDLE ;;
      *) mark=$RUNNING ;;
    esac
    return
  fi

  stat=$(<"/proc/$pid/stat")
  # shellcheck disable=SC2086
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

  # Unreadable processes report literal "0" in /proc/PID/wchan (e.g. sudo/root).
  if [ -z "$wchan" ] || [ "$wchan" = 0 ]; then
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

while IFS=$'\x1f' read -r win sid active seen cmd title pid tty paneid state since kind; do
  if [ "$win" != "$cur" ]; then
    flush
    cur=$win acc="" attn="" work="" looking="" skip=""
    [[ $flushed == *" $win "* ]] && skip=1
    [ "$active" = 1 ] && [[ $focused == *" $sid "* ]] && looking=1
  fi
  [ -z "$skip" ] || continue
  if agent_is_pane "$cmd" "$state" "$kind"; then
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
      *)
        agent_id_for_pane "$cmd" "$kind"
        agent_infer_state "$AGENT_RESOLVED_ID" "$pid" "$title"
        if [[ "$AGENT_INFERRED_STATE" == "working" ]]; then
          mark=$WORKING
        else
          mark=$DONE_SEEN
        fi
        ;;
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
  -F $'#{window_id}\x1f#{session_id}\x1f#{window_active}\x1f#{@seen_at}\x1f#{pane_current_command}\x1f#{pane_title}\x1f#{pane_pid}\x1f#{pane_tty}\x1f#{pane_id}\x1f#{@claude_state}\x1f#{@claude_state_since}\x1f#{@agent_kind}' \
  2>/dev/null | agent_unescape_us)
flush

((${#args[@]})) || exit 0
tmux "${args[@]}" 2>/dev/null
