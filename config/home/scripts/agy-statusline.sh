#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-state.sh
source "$SCRIPT_DIR/agent-state.sh"

BOOKMARKS="$HOME/.claude/bookmarks.tsv"

in="$(cat)"
IFS=$'\x1f' read -r sid title model dir raw_state pending vim_mode ctx_pct subs_count sub_names \
  < <(printf '%s' "$in" | jq -r '[
    (.conversation_id // .session_id // ""),
    ((.conversation_title // "") | gsub("[\\r\\n\\u001f]+"; " ")),
    (.model.display_name // .model.id // ""),
    (.workspace.current_dir // .cwd // ""),
    (.agent_state // ""),
    ((.tool_confirmation_pending // false) | tostring),
    (.vim.mode // ""),
    ((.context_window.used_percentage // "") | tostring),
    (([.subagents[]? | select(.status == "running")] | length) | tostring),
    ([.subagents[]? | select(.status == "running") | (.role // .name // "sub")] | group_by(.) | map(if length > 1 then "\(length)×\(.[0])" else .[0] end) | join(","))
  ] | join("\u001f")' 2>/dev/null)

agent_state_set_vim_cursor "$vim_mode"

if [[ -n "${TMUX_PANE:-}" ]]; then
  mapped=""
  asking_flag="$(tmux show-option -qvp -t "$TMUX_PANE" @agent_asking_tool 2>/dev/null)"
  if [[ "$pending" == "true" ]]; then
    mapped="blocked"
  elif [[ "$asking_flag" == "1" && "$raw_state" == "tool_use" ]]; then
    mapped="asking"
  else
    case "$raw_state" in
      working | tool_use | initializing) mapped="working" ;;
      reviewing) mapped="asking" ;;
      authenticating) mapped="blocked" ;;
      idle | error) mapped="done" ;;
    esac
  fi

  clean_title="$(printf '%s' "$title" | agent_state_one_line 160)"
  set_args=(--agent agy --pane "$TMUX_PANE" --subs "${subs_count:-0}" --sub-names "${sub_names:-}")
  [[ -n "$sid" ]] && set_args+=(--session "$sid")
  [[ -n "$mapped" ]] && set_args+=(--state "$mapped")
  [[ "$mapped" != "asking" && "$asking_flag" == "1" ]] && set_args+=(--asking-tool "")
  [[ -n "$clean_title" ]] && set_args+=(--last "$clean_title")
  agent_state_set "${set_args[@]}"
fi

out=""
if [[ -n "$sid" && -f "$BOOKMARKS" ]] && grep -q "^$sid	" "$BOOKMARKS"; then
  label="$(grep -m1 "^$sid	" "$BOOKMARKS" | cut -f2)"
  out+=$'\033[1;33m★'"${label:+ [$label]}"$'\033[0m '
fi

[[ -n "$dir" ]] && out+=$'\033[36m'"${dir/#$HOME/\~}"$'\033[0m'
branch="$(git -C "${dir:-.}" branch --show-current 2>/dev/null)"
[[ -n "$branch" ]] && out+=$'  \033[35m'"$branch"$'\033[0m'
[[ -n "$model" ]] && out+=$'  \033[2m'"$model"$'\033[0m'

if [[ -n "$ctx_pct" ]]; then
  ctx_int="${ctx_pct%.*}"
  if [[ "$ctx_int" =~ ^[0-9]+$ ]]; then
    ctx_col=$'\033[2m'
    if [[ "$ctx_int" -ge 85 ]]; then
      ctx_col=$'\033[1;31m'
    elif [[ "$ctx_int" -ge 65 ]]; then
      ctx_col=$'\033[33m'
    fi
    out+="  ${ctx_col}${ctx_int}%"$'\033[0m'
  fi
fi

if [[ -x "$HOME/scripts/centinel-slot.sh" ]]; then
  slot="$("$HOME/scripts/centinel-slot.sh" <<<"$in" 2>/dev/null)"
  [[ -n "$slot" ]] && out+=$'  \033[33m'"⧉ $slot"$'\033[0m'
fi

case "${subs_count:-0}" in
  '' | 0) ;;
  *) out+=$'  \033[38;5;215m'"↳ $subs_count"$'\033[0m' ;;
esac

if [[ -n "${TMUX_PANE:-}" ]]; then
  budget="$(tmux show-option -qvp -t "$TMUX_PANE" @claude_budget 2>/dev/null)"
  started="$(tmux show-option -qvp -t "$TMUX_PANE" @claude_started 2>/dev/null)"
  if [[ -n "$budget" && -n "$started" ]]; then
    printf -v now '%(%s)T' -1
    used=$((now - started))
    col=$'\033[2m'
    [[ "$used" -gt "$budget" ]] && col=$'\033[1;31m'
    out+="  ${col}$((used / 60))/$((budget / 60))m"$'\033[0m'
  fi
fi

printf '%s' "$out"
