#!/usr/bin/env bash
set -u

_AGENT_STATE_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=agent-lib.sh
source "$_AGENT_STATE_DIR/agent-lib.sh"

AGENT_FLEET_RUN="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/claude-fleet"
AGENT_SUBS_ROOT="$AGENT_FLEET_RUN/subs"

agent_state_one_line() {
  tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' | head -c "${1:-160}"
}

agent_state_notify_file() {
  local pane="$1"
  printf '%s/claude-notify%s' "${TMPDIR:-/tmp}" "${pane//%/.}"
}

agent_state_close_notification() {
  local pane="$1" file id
  file="$(agent_state_notify_file "$pane")"
  id="$(cat "$file" 2>/dev/null)" || return 0
  rm -f "$file"
  [[ -n "$id" ]] || return 0
  command -v gdbus >/dev/null 2>&1 || return 0
  gdbus call --session \
    --dest org.freedesktop.Notifications \
    --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.CloseNotification "$id" >/dev/null 2>&1 || true
}

agent_state_send_notification() {
  local pane="$1" agent="$2" state="$3" loc dir label title body file
  command -v notify-send >/dev/null 2>&1 || return 0
  loc="$(tmux display-message -p -t "$pane" '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null)"
  dir="$(basename "$(tmux display-message -p -t "$pane" '#{pane_current_path}' 2>/dev/null)")"
  label="$(agent_label "$agent")"
  if [[ "$state" == "asking" ]]; then
    title="$label is asking · $loc"
    body="$dir — waiting on your answer"
  else
    title="$label is blocked · $loc"
    body="$dir — needs permission"
  fi
  file="$(agent_state_notify_file "$pane")"
  agent_state_close_notification "$pane"
  notify-send -p -u critical -a "${agent:-agent}" -i utilities-terminal "$title" "$body" \
    >"$file" 2>/dev/null || true
}

agent_state_parse_budget() {
  printf '%s' "$1" | grep -oiE '(budget|eta)[: ]+[0-9]+ ?(m|min|h|hr)' | head -1 |
    awk '{ v=$0; sub(/^[^0-9]*/, "", v); n=v+0; if (v ~ /h/) n*=3600; else n*=60; print n }'
}

agent_state_ancestor_tty() {
  local pid=$PPID tty
  while [[ -n "$pid" && "$pid" -gt 1 ]]; do
    tty=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')
    if [[ -n "$tty" && "$tty" != "?" ]]; then
      printf '/dev/%s' "$tty"
      return 0
    fi
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
  return 1
}

agent_state_set_vim_cursor() {
  local mode="$1" shape tty
  [[ -n "$mode" ]] || return 0
  [[ "$mode" == "INSERT" ]] && shape=6 || shape=2
  tty="$(agent_state_ancestor_tty)" || return 0
  [[ -n "$tty" && -w "$tty" ]] && printf '\033[%s q' "$shape" >"$tty"
}

agent_state_set() {
  local pane="${TMUX_PANE:-}" agent="" state="" session="" started="" budget=""
  local task="" tasks="" subs="" sub_names="" last="" asking_tool=""
  local has_subs=0 has_sub_names=0 has_asking_tool=0 force_started=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pane) pane="$2"; shift 2 ;;
      --agent) agent="$2"; shift 2 ;;
      --state) state="$2"; shift 2 ;;
      --session) session="$2"; shift 2 ;;
      --started) started="$2"; shift 2 ;;
      --reset-started) force_started=1; shift ;;
      --budget) budget="$2"; shift 2 ;;
      --task) task="$2"; shift 2 ;;
      --tasks) tasks="$2"; shift 2 ;;
      --subs) subs="$2"; has_subs=1; shift 2 ;;
      --sub-names) sub_names="$2"; has_sub_names=1; shift 2 ;;
      --last) last="$2"; shift 2 ;;
      --asking-tool) asking_tool="$2"; has_asking_tool=1; shift 2 ;;
      *) shift ;;
    esac
  done

  [[ -n "$pane" ]] || return 0
  command -v tmux >/dev/null 2>&1 || return 0

  local now cur_state cur_started cur_session cur_subs cur_sub_names cur_last cur_task cur_tasks cur_kind cur_asking_tool
  printf -v now '%(%s)T' -1

  IFS=$'\x1f' read -r cur_state cur_started cur_session cur_subs cur_sub_names cur_last cur_task cur_tasks cur_kind cur_asking_tool \
    < <(tmux display-message -p -t "$pane" \
      $'#{@claude_state}\x1f#{@claude_started}\x1f#{@claude_session}\x1f#{@claude_subs}\x1f#{@claude_sub_names}\x1f#{@claude_last}\x1f#{@claude_task}\x1f#{@claude_tasks}\x1f#{@agent_kind}\x1f#{@agent_asking_tool}' \
      2>/dev/null | agent_unescape_us)

  local args=()
  add_opt() {
    ((${#args[@]})) && args+=(";")
    if [[ -z "$2" && "${3:-}" == "unset" ]]; then
      args+=(set-option -pu -t "$pane" "$1")
    else
      args+=(set-option -p -t "$pane" "$1" "$2")
    fi
  }

  local state_changed=0
  if [[ -n "$agent" && "$agent" != "$cur_kind" ]]; then
    add_opt @agent_kind "$agent"
  fi
  if [[ -n "$session" && "$session" != "$cur_session" ]]; then
    add_opt @claude_session "$session"
  fi
  if [[ "$force_started" -eq 1 ]]; then
    add_opt @claude_started "${started:-$now}"
  elif [[ -z "$cur_started" && ( -n "$started" || -n "$session" || -n "$state" ) ]]; then
    add_opt @claude_started "${started:-$now}"
  fi
  if [[ -n "$budget" ]]; then
    add_opt @claude_budget "$budget"
  fi
  if [[ "$has_subs" -eq 1 && "$subs" != "$cur_subs" ]]; then
    add_opt @claude_subs "$subs"
  fi
  if [[ "$has_sub_names" -eq 1 && "$sub_names" != "$cur_sub_names" ]]; then
    add_opt @claude_sub_names "$sub_names"
  fi
  if [[ -n "$last" && "$last" != "$cur_last" ]]; then
    add_opt @claude_last "$last"
  fi
  if [[ -n "$tasks" && "$tasks" != "$cur_tasks" ]]; then
    add_opt @claude_tasks "$tasks"
  fi
  if [[ -n "$task" && "$task" != "$cur_task" ]]; then
    add_opt @claude_task "$task"
    add_opt @claude_task_since "$now"
  fi
  if [[ "$has_asking_tool" -eq 1 && "$asking_tool" != "$cur_asking_tool" ]]; then
    if [[ -n "$asking_tool" ]]; then
      add_opt @agent_asking_tool "$asking_tool"
    else
      add_opt @agent_asking_tool "" unset
    fi
  fi
  if [[ -n "$state" && "$state" != "$cur_state" ]]; then
    state_changed=1
    add_opt @claude_state "$state"
    add_opt @claude_state_since "$now"
  fi

  ((${#args[@]})) || return 0
  args+=(";" refresh-client -S)
  tmux "${args[@]}" 2>/dev/null || true

  if [[ "$state_changed" -eq 1 ]]; then
    case "$state" in
      asking | blocked)
        agent_state_send_notification "$pane" "${agent:-$cur_kind}" "$state"
        ;;
      *)
        agent_state_close_notification "$pane"
        ;;
    esac
  fi
}

agent_state_clear() {
  local pane="${TMUX_PANE:-}" session=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pane) pane="$2"; shift 2 ;;
      --session) session="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$pane" ]] || return 0
  command -v tmux >/dev/null 2>&1 || return 0

  if [[ -z "$session" ]]; then
    session="$(tmux show-option -qvp -t "$pane" @claude_session 2>/dev/null)"
  fi
  agent_state_close_notification "$pane"

  local args=() opt
  for opt in @agent_kind @agent_asking_tool @claude_state @claude_state_since @claude_session \
             @claude_started @claude_budget @claude_task @claude_task_since @claude_subs \
             @claude_sub_names @claude_last @claude_tasks; do
    ((${#args[@]})) && args+=(";")
    args+=(set-option -pu -t "$pane" "$opt")
  done
  args+=(";" refresh-client -S)
  tmux "${args[@]}" 2>/dev/null || true

  if [[ -n "$session" ]]; then
    rm -rf "$AGENT_SUBS_ROOT/$session" "$AGENT_FLEET_RUN/tasks/$session.json" "$AGENT_FLEET_RUN/actions/$session.log" 2>/dev/null || true
  fi
}

agent_state_log_action() {
  local session="" tool="" detail="" now file
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --session) session="$2"; shift 2 ;;
      --tool) tool="$2"; shift 2 ;;
      --detail) detail="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$session" && -n "$tool" ]] || return 0
  printf -v now '%(%s)T' -1
  detail="$(printf '%s' "$detail" | agent_state_one_line 100)"
  file="$AGENT_FLEET_RUN/actions/$session.log"
  mkdir -p "$(dirname "$file")"
  printf '%s\t%s\t%s\n' "$now" "$tool" "$detail" >>"$file"
  if [[ "$(wc -l <"$file")" -gt 80 ]]; then
    tail -60 "$file" >"$file.tmp" && mv -f "$file.tmp" "$file"
  fi
}

agent_state_stamp_tasks() {
  local pane="$1" session="$2" file summary current
  file="$AGENT_FLEET_RUN/tasks/$session.json"
  [[ -s "$file" ]] || return 0
  summary="$(jq -r '[.[] | .status] | "\(map(select(. == "completed")) | length)/\(length)"' "$file" 2>/dev/null)"
  current="$(jq -r '[.[] | select(.status == "in_progress") | .subject][0] // ""' "$file" 2>/dev/null | agent_state_one_line 160)"
  agent_state_set --pane "$pane" --tasks "$summary" --task "$current"
}

agent_state_tasks_replace() {
  local pane="${TMUX_PANE:-}" session="" file
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pane) pane="$2"; shift 2 ;;
      --session) session="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$session" ]] || return 0
  file="$AGENT_FLEET_RUN/tasks/$session.json"
  mkdir -p "$(dirname "$file")"
  cat >"$file.tmp" 2>/dev/null && mv -f "$file.tmp" "$file"
  [[ -n "$pane" ]] && agent_state_stamp_tasks "$pane" "$session"
}

agent_state_task_set() {
  local pane="${TMUX_PANE:-}" session="" id="" subject="" status="" file
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pane) pane="$2"; shift 2 ;;
      --session) session="$2"; shift 2 ;;
      --id) id="$2"; shift 2 ;;
      --subject) subject="$2"; shift 2 ;;
      --status) status="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$session" && -n "$id" ]] || return 0
  file="$AGENT_FLEET_RUN/tasks/$session.json"
  mkdir -p "$(dirname "$file")"
  [[ -s "$file" ]] || echo '{}' >"$file"
  jq -c --arg id "$id" --arg subject "$subject" --arg status "$status" \
    '.[$id] = ((.[$id] // {}) + (if $subject != "" then {subject: $subject} else {} end) + (if $status != "" then {status: $status} else {} end))' \
    "$file" >"$file.tmp" 2>/dev/null && mv -f "$file.tmp" "$file"
  [[ -n "$pane" ]] && agent_state_stamp_tasks "$pane" "$session"
}

agent_state_stamp_subs() {
  local pane="$1" session="$2" dir="$AGENT_SUBS_ROOT/$session" n=0 names=""
  if [[ -d "$dir" ]]; then
    n="$(find "$dir" -type f 2>/dev/null | wc -l | tr -d ' ')"
    names="$(cat "$dir"/* 2>/dev/null | sort | uniq -c | sort -rn |
      awk '{printf "%s%s%s", (NR>1?",":""), ($1>1?$1"×":""), $2}')"
  fi
  agent_state_set --pane "$pane" --subs "$n" --sub-names "$names"
}

agent_state_sub_start() {
  local pane="${TMUX_PANE:-}" session="" sub_id="" sub_type=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pane) pane="$2"; shift 2 ;;
      --session) session="$2"; shift 2 ;;
      --sub-id) sub_id="$2"; shift 2 ;;
      --type) sub_type="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$session" && -n "$sub_id" ]] || return 0
  mkdir -p "$AGENT_SUBS_ROOT/$session"
  printf '%s\n' "$sub_type" >"$AGENT_SUBS_ROOT/$session/$sub_id"
  [[ -n "$pane" ]] && agent_state_stamp_subs "$pane" "$session"
}

agent_state_sub_stop() {
  local pane="${TMUX_PANE:-}" session="" sub_id=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pane) pane="$2"; shift 2 ;;
      --session) session="$2"; shift 2 ;;
      --sub-id) sub_id="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$session" && -n "$sub_id" ]] || return 0
  rm -f "$AGENT_SUBS_ROOT/$session/$sub_id" 2>/dev/null || true
  [[ -n "$pane" ]] && agent_state_stamp_subs "$pane" "$session"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  cmd="${1:-}"
  shift || true
  case "$cmd" in
    set) agent_state_set "$@" ;;
    clear) agent_state_clear "$@" ;;
    action) agent_state_log_action "$@" ;;
    tasks-json) agent_state_tasks_replace "$@" ;;
    task-set) agent_state_task_set "$@" ;;
    sub-start) agent_state_sub_start "$@" ;;
    sub-stop) agent_state_sub_stop "$@" ;;
    stamp-subs) agent_state_stamp_subs "$@" ;;
    *) exit 1 ;;
  esac
fi
