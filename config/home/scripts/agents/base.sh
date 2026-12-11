#!/usr/bin/env bash

AGENT_HAS_PROC=""
[[ -d /proc/self ]] && AGENT_HAS_PROC=1

agent_base_reset_spec() {
  AGENT_ID=""
  AGENT_LABEL=""
  AGENT_BADGE=""
  AGENT_COMMS=""
  AGENT_CONTINUE_CMD=""
  AGENT_LAUNCH_CMD=""
}

agent_base_first_child() {
  local kids
  AGENT_CHILD_PID=""
  kids=$(<"/proc/$1/task/$1/children") 2>/dev/null || return 1
  AGENT_CHILD_PID="${kids%% *}"
  [[ -n "$AGENT_CHILD_PID" ]]
}

agent_base_find_proc() {
  local cur="$1" comms=" $2 " comm
  AGENT_PROC_PID=""
  [[ -n "$AGENT_HAS_PROC" ]] || return 1
  for _ in 1 2 3 4; do
    comm=$(<"/proc/$cur/comm") 2>/dev/null || return 1
    if [[ "$comms" == *" $comm "* ]]; then
      AGENT_PROC_PID="$cur"
      return 0
    fi
    agent_base_first_child "$cur" || return 1
    cur="$AGENT_CHILD_PID"
  done
  return 1
}

agent_base_infer_state() {
  local id="$1" pid="$2" comms kids shpid
  AGENT_INFERRED_STATE="done"
  [[ -n "$AGENT_HAS_PROC" && -n "$pid" ]] || return 0
  comms="${AGENT_COMMS_MAP[$id]:-$id}"
  if agent_base_find_proc "$pid" "$comms"; then
    kids=$(<"/proc/$AGENT_PROC_PID/task/$AGENT_PROC_PID/children") 2>/dev/null || kids=""
    for shpid in $kids; do
      if [[ -n "$(<"/proc/$shpid/task/$shpid/children")" ]] 2>/dev/null; then
        AGENT_INFERRED_STATE="working"
        return 0
      fi
    done
  fi
}

agent_base_strip_title() {
  local title="$1"
  title="${title#"${title%%[![:space:]]*}"}"
  title="${title%"${title##*[![:space:]]}"}"
  AGENT_STRIPPED_TITLE="$title"
}

agent_base_continue_cmd() {
  local id="$1"
  printf '%s' "${AGENT_CONTINUE_MAP[$id]:-$id}"
}

agent_base_launch_cmd() {
  local id="$1" prompt="${2:-}" base
  base="${AGENT_LAUNCH_MAP[$id]:-$id}"
  if [[ -n "$prompt" ]]; then
    printf '%s %q' "$base" "$prompt"
  else
    agent_base_continue_cmd "$id"
  fi
}
