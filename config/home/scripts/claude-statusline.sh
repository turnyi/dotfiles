#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-state.sh
source "$SCRIPT_DIR/agent-state.sh"

BOOKMARKS="$HOME/.claude/bookmarks.tsv"

in="$(cat)"
sid="$(jq -r '.session_id // empty' <<<"$in")"
model="$(jq -r '.model.display_name // empty' <<<"$in")"
dir="$(jq -r '.workspace.current_dir // .cwd // empty' <<<"$in")"
vim_mode="$(jq -r '.vim.mode // empty' <<<"$in")"

# Claude Code (2.1.x) never emits DECSCUSR itself; write shape directly to the ancestor pts.
agent_state_set_vim_cursor "$vim_mode"

out=""
if [ -n "$sid" ] && [ -f "$BOOKMARKS" ] && grep -q "^$sid	" "$BOOKMARKS"; then
  label=$(grep -m1 "^$sid	" "$BOOKMARKS" | cut -f2)
  out+=$'\033[1;33m★'"${label:+ [$label]}"$'\033[0m '
fi
if [ "${1:-}" = --prefix ]; then
  printf '%s' "$out"
  exit 0
fi
out+=$'\033[36m'"${dir/#$HOME/\~}"$'\033[0m'
branch=$(git -C "$dir" branch --show-current 2>/dev/null)
[ -n "$branch" ] && out+=$'  \033[35m'"$branch"$'\033[0m'
[ -n "$model" ] && out+=$'  \033[2m'"$model"$'\033[0m'
slot=$("$HOME/scripts/centinel-slot.sh" <<<"$in" 2>/dev/null)
[ -n "$slot" ] && out+=$'  \033[33m'"⧉ $slot"$'\033[0m'
if [ -n "${TMUX_PANE:-}" ]; then
  subs=$(tmux show-option -qvp -t "$TMUX_PANE" @claude_subs 2>/dev/null)
  case "$subs" in '' | 0) ;; *) out+=$'  \033[38;5;215m'"↳ $subs"$'\033[0m' ;; esac
  budget=$(tmux show-option -qvp -t "$TMUX_PANE" @claude_budget 2>/dev/null)
  started=$(tmux show-option -qvp -t "$TMUX_PANE" @claude_started 2>/dev/null)
  if [ -n "$budget" ] && [ -n "$started" ]; then
    used=$(($(date +%s) - started))
    col=$'\033[2m'
    [ "$used" -gt "$budget" ] && col=$'\033[1;31m'
    out+="  ${col}$((used / 60))/$((budget / 60))m"$'\033[0m'
  fi
fi
printf '%s' "$out"
