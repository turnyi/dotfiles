#!/usr/bin/env bash

[[ -n "${_AGENT_LIB_LOADED:-}" ]] && return 0
_AGENT_LIB_LOADED=1

_AGENT_LIB_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

declare -a AGENT_IDS=()
declare -A AGENT_LABEL_MAP=()
declare -A AGENT_BADGE_MAP=()
declare -A AGENT_COMMS_MAP=()
declare -A AGENT_COMM_TO_ID=()
declare -A AGENT_CONTINUE_MAP=()
declare -A AGENT_LAUNCH_MAP=()

# tmux before 3.5 prints control characters in -F output as octal text (\037).
agent_unescape_us() {
  sed 's/\\037/\x1f/g'
}

agent_register() {
  local id="$AGENT_ID" comm
  [[ -n "$id" ]] || return 1
  if [[ -z "${AGENT_LABEL_MAP[$id]+x}" ]]; then
    AGENT_IDS+=("$id")
  fi
  AGENT_LABEL_MAP["$id"]="${AGENT_LABEL:-$id}"
  AGENT_BADGE_MAP["$id"]="${AGENT_BADGE:-${id:0:2}}"
  AGENT_COMMS_MAP["$id"]="${AGENT_COMMS:-$id}"
  AGENT_CONTINUE_MAP["$id"]="${AGENT_CONTINUE_CMD:-$id}"
  AGENT_LAUNCH_MAP["$id"]="${AGENT_LAUNCH_CMD:-$id}"
  for comm in ${AGENT_COMMS_MAP[$id]}; do
    AGENT_COMM_TO_ID["$comm"]="$id"
  done
}

# shellcheck source=agents/base.sh
source "$_AGENT_LIB_DIR/agents/base.sh"

for _agent_dir in "$_AGENT_LIB_DIR/agents" "${XDG_CONFIG_HOME:-$HOME/.config}/agents"; do
  [[ -d "$_agent_dir" ]] || continue
  for _agent_file in "$_agent_dir"/*.sh; do
    [[ -f "$_agent_file" ]] || continue
    [[ "$(basename "$_agent_file")" == "base.sh" ]] && continue
    agent_base_reset_spec
    # shellcheck source=/dev/null
    source "$_agent_file"
  done
done
unset _agent_dir _agent_file

agent_is_comm() {
  [[ -n "${1:-}" && -n "${AGENT_COMM_TO_ID[$1]+x}" ]]
}

agent_id_for_pane() {
  local cmd="${1:-}" kind="${2:-}"
  AGENT_RESOLVED_ID=""
  if [[ -n "$kind" && -n "${AGENT_LABEL_MAP[$kind]+x}" ]]; then
    AGENT_RESOLVED_ID="$kind"
  elif [[ -n "$cmd" && -n "${AGENT_COMM_TO_ID[$cmd]+x}" ]]; then
    AGENT_RESOLVED_ID="${AGENT_COMM_TO_ID[$cmd]}"
  elif [[ -n "$kind" ]]; then
    AGENT_RESOLVED_ID="$kind"
  fi
}

agent_is_pane() {
  local cmd="${1:-}" state="${2:-}" kind="${3:-}"
  agent_is_comm "$cmd" || [[ -n "$state" ]] || [[ -n "$kind" ]]
}

agent_label() {
  local id="${1:-}"
  printf '%s' "${AGENT_LABEL_MAP[$id]:-${id:-Agent}}"
}

agent_badge() {
  local id="${1:-}"
  printf '%s' "${AGENT_BADGE_MAP[$id]:-AG}"
}

agent_all_comms() {
  local id comm
  for id in "${AGENT_IDS[@]}"; do
    for comm in ${AGENT_COMMS_MAP[$id]}; do
      printf '%s\n' "$comm"
    done
  done | sort -u
}

agent_comms_regex() {
  local out="" comm
  while IFS= read -r comm; do
    [[ -n "$comm" ]] || continue
    out="${out:+$out|}$comm"
  done < <(agent_all_comms)
  printf '^(%s)$' "$out"
}

agent_infer_state() {
  local id="${1:-}" pid="${2:-}" title="${3:-}"
  if [[ -n "$id" ]] && declare -F "agent_${id}_infer_state" >/dev/null 2>&1; then
    "agent_${id}_infer_state" "$pid" "$title"
  else
    agent_base_infer_state "$id" "$pid" "$title"
  fi
}

agent_strip_title() {
  local id="${1:-}" title="${2:-}"
  if [[ -n "$id" ]] && declare -F "agent_${id}_strip_title" >/dev/null 2>&1; then
    "agent_${id}_strip_title" "$title"
  else
    agent_base_strip_title "$title"
  fi
}

agent_continue_cmd() {
  local id="${1:-${DEFAULT_AGENT:-claude}}"
  if declare -F "agent_${id}_continue_cmd" >/dev/null 2>&1; then
    "agent_${id}_continue_cmd"
  else
    agent_base_continue_cmd "$id"
  fi
}

agent_launch_cmd() {
  local id="${1:-${DEFAULT_AGENT:-claude}}" prompt="${2:-}"
  if declare -F "agent_${id}_launch_cmd" >/dev/null 2>&1; then
    "agent_${id}_launch_cmd" "$prompt"
  else
    agent_base_launch_cmd "$id" "$prompt"
  fi
}
