#!/usr/bin/env bash
set -u

[ -n "${TMUX_PANE:-}" ] || exit 0
command -v tmux >/dev/null 2>&1 || exit 0

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-state.sh
source "$SCRIPT_DIR/agent-state.sh"

payload="$(cat)"
field() { printf '%s' "$payload" | jq -r "$1 // empty" 2>/dev/null; }

event="$(field .hook_event_name)"
tool="$(field .tool_name)"
session="$(field .session_id)"
printf -v now '%(%s)T' -1

case "$event" in
  SessionStart)
    agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session"
    agent_state_stamp_subs "$TMUX_PANE" "$session"
    exit 0
    ;;
  SessionEnd)
    agent_state_clear --pane "$TMUX_PANE" --session "$session"
    exit 0
    ;;
  UserPromptSubmit)
    budget="$(agent_state_parse_budget "$(field .prompt)")"
    if [[ -n "$budget" && "$budget" -gt 0 ]]; then
      agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" \
        --state working --budget "$budget" --reset-started
    else
      agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state working
    fi
    exit 0
    ;;
  Stop)
    last="$(field .last_assistant_message | agent_state_one_line 160)"
    agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state done --last "$last"
    exit 0
    ;;
  PreToolUse)
    detail="$(printf '%s' "$payload" | jq -r '.tool_input | (.file_path // .command // .pattern // .description // .subject // .prompt // .url // .query // (if .taskId then "#\(.taskId) \(.status // "")" else "" end)) | tostring' 2>/dev/null)"
    agent_state_log_action --session "$session" --tool "$tool" --detail "$detail"
    case "$tool" in
      AskUserQuestion | ExitPlanMode)
        agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state asking
        ;;
      TodoWrite)
        printf '%s' "$payload" |
          jq -c '[.tool_input.todos[]?] | to_entries | map({key: ("todo-" + (.key|tostring)), value: {subject: (.value.activeForm // .value.content), status: .value.status}}) | from_entries' 2>/dev/null |
          agent_state_tasks_replace --pane "$TMUX_PANE" --session "$session"
        agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state working
        ;;
      TaskUpdate)
        agent_state_task_set --pane "$TMUX_PANE" --session "$session" \
          --id "$(field .tool_input.taskId)" \
          --subject "$(field .tool_input.subject | agent_state_one_line 160)" \
          --status "$(field .tool_input.status)"
        agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state working
        ;;
      *)
        agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state working
        ;;
    esac
    exit 0
    ;;
  PostToolUse)
    [[ "$tool" == "TaskCreate" ]] || exit 0
    created="$(printf '%s' "$payload" | jq -r '.tool_response | if type == "string" then . else (.content // .result // .text // tostring) end | tostring' 2>/dev/null | grep -oE 'Task #[0-9]+ created successfully: [^"}]*' | head -1)"
    id="$(printf '%s' "$created" | grep -oE '#[0-9]+' | tr -d '#')"
    subject="$(printf '%s' "$created" | sed -E 's/^Task #[0-9]+ created successfully: //' | agent_state_one_line 160)"
    [[ -n "$subject" ]] || subject="$(field .tool_input.subject | agent_state_one_line 160)"
    [[ -n "$id" ]] || id="new-$now"
    agent_state_task_set --pane "$TMUX_PANE" --session "$session" --id "$id" --subject "$subject" --status pending
    exit 0
    ;;
  Notification)
    case "$(field .notification_type)" in
      permission_prompt)
        agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state blocked
        ;;
      elicitation_dialog | agent_needs_input)
        agent_state_set --agent claude --pane "$TMUX_PANE" --session "$session" --state asking
        ;;
    esac
    exit 0
    ;;
  SubagentStart)
    agent_state_sub_start --pane "$TMUX_PANE" --session "$session" \
      --sub-id "$(field .agent_id)" --type "$(field .agent_type)"
    exit 0
    ;;
  SubagentStop)
    agent_state_sub_stop --pane "$TMUX_PANE" --session "$session" --sub-id "$(field .agent_id)"
    exit 0
    ;;
esac

exit 0
