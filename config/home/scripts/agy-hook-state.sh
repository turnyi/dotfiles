#!/usr/bin/env bash
set -u

payload="$(cat)"
field() { printf '%s' "$payload" | jq -r "$1 // empty" 2>/dev/null; }

event="$(field '.hookEventName // .hook_event_name // .event')"
[[ -n "$event" ]] || event="${1:-}"

emit_reply() {
  case "$event" in
    PreToolUse | Stop) printf '{"decision":"allow"}\n' ;;
    *) printf '{}\n' ;;
  esac
}

if [[ -z "${TMUX_PANE:-}" ]] || ! command -v tmux >/dev/null 2>&1; then
  emit_reply
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-state.sh
source "$SCRIPT_DIR/agent-state.sh"

tool="$(field '.toolCall.name // .tool_name')"
session="$(field '.conversationId // .sessionId // .conversation_id // .session_id')"
[[ -n "$session" ]] || session="${ANTIGRAVITY_CONVERSATION_ID:-}"

case "$event" in
  SessionStart)
    agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state done --asking-tool ""
    ;;
  SessionEnd)
    agent_state_clear --pane "$TMUX_PANE" --session "$session"
    ;;
  UserPromptSubmit)
    budget="$(agent_state_parse_budget "$(field '.prompt // .userPrompt // .user_prompt')")"
    if [[ -n "$budget" && "$budget" -gt 0 ]]; then
      agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" \
        --state working --asking-tool "" --budget "$budget" --reset-started
    else
      agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state working --asking-tool ""
    fi
    ;;
  Stop)
    last="$(field '.lastAssistantMessage // .last_assistant_message // .response // .message' | agent_state_one_line 160)"
    agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state done --asking-tool "" --last "$last"
    ;;
  PreToolUse)
    detail="$(printf '%s' "$payload" | jq -r '(.toolCall.args // .tool_input // {}) | (.Path // .CommandLine // .Role // .Description // .Prompt // .query // .ToolName // .file_path // .command // "") | tostring' 2>/dev/null)"
    agent_state_log_action --session "$session" --tool "$tool" --detail "$detail"
    case "$tool" in
      ask_question)
        agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state asking --asking-tool 1
        ;;
      update_steps)
        printf '%s' "$payload" |
          jq -c '[(.toolCall.args.steps // .tool_input.steps // [])[]] | to_entries | map({key: ("step-" + (.key|tostring)), value: {subject: .value.title, status: (if .value.status == "done" then "completed" elif .value.status == "in_progress" then "in_progress" else "pending" end)}}) | from_entries' 2>/dev/null |
          agent_state_tasks_replace --pane "$TMUX_PANE" --session "$session"
        agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state working --asking-tool ""
        ;;
      *)
        agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state working --asking-tool ""
        ;;
    esac
    ;;
  PostToolUse)
    if [[ "$tool" == "ask_question" ]]; then
      agent_state_set --agent agy --pane "$TMUX_PANE" --session "$session" --state working --asking-tool ""
    fi
    ;;
esac

emit_reply
exit 0
