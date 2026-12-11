#!/usr/bin/env bash
set -u

S="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-lib.sh
source "$S/agent-lib.sh"

CACHE="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/claude-fleet/bg-blocked"

blocked=0; asking=0; working=0; idle=0; subs=0

while IFS=$'\x1f' read -r cmd state n title pid kind; do
  agent_is_pane "$cmd" "$state" "$kind" || continue
  if [ -z "$state" ]; then
    agent_id_for_pane "$cmd" "$kind"
    agent_infer_state "$AGENT_RESOLVED_ID" "$pid" "$title"
    state="$AGENT_INFERRED_STATE"
  fi
  case "$state" in
    blocked) blocked=$((blocked + 1)) ;;
    asking) asking=$((asking + 1)) ;;
    working) working=$((working + 1)) ;;
    *) idle=$((idle + 1)) ;;
  esac
  case "$n" in '' | *[!0-9]*) ;; *) subs=$((subs + n)) ;; esac
done < <(tmux list-panes -a \
  -F $'#{pane_current_command}\x1f#{@claude_state}\x1f#{@claude_subs}\x1f#{pane_title}\x1f#{pane_pid}\x1f#{@agent_kind}' \
  2>/dev/null | agent_unescape_us)

mkdir -p "$(dirname "$CACHE")"
if [ ! -f "$CACHE" ] || [ "$(($(date +%s) - $(stat -c %Y "$CACHE")))" -gt 30 ]; then
  claude agents --json 2>/dev/null |
    jq '[.[] | select(.kind == "background" and .state == "blocked")] | length' >"$CACHE.tmp" 2>/dev/null &&
    mv -f "$CACHE.tmp" "$CACHE"
fi
bg="$(cat "$CACHE" 2>/dev/null || echo 0)"
case "$bg" in '' | *[!0-9]*) bg=0 ;; esac
blocked=$((blocked + bg))

[ $((blocked + asking + working + idle)) -eq 0 ] && exit 0

out=""
[ "$blocked" -gt 0 ] && out="$out#[fg=#fc5d7c,bold]! $blocked#[fg=default,nobold]  "
[ "$asking" -gt 0 ] && out="$out#[fg=#b39df3,bold]? $asking#[fg=default,nobold]  "
[ "$working" -gt 0 ] && out="$out#[fg=#76cce0]● $working#[fg=default]  "
[ "$idle" -gt 0 ] && out="$out#[fg=#9ed072]✓ $idle#[fg=default]  "
[ "$subs" -gt 0 ] && out="$out#[fg=#f39660]↳ $subs#[fg=default]  "

slots="$("$S/centinel-slots.sh" --summary 2>/dev/null)"
if [ -n "$slots" ] && [ "${slots%%/*}" -gt 0 ]; then
  out="$out#[fg=#e7c664]⧉ $slots#[fg=default]  "
fi

printf '%s' "$out"
