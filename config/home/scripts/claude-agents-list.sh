#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-lib.sh
source "$SCRIPT_DIR/agent-lib.sh"

STATE="${TMPDIR:-/tmp}/claude-agents.state"
NOTIFY="${CLAUDE_AGENTS_NOTIFY:-0}"

printf -v now '%(%s)T' -1
prev="$(cat "$STATE" 2>/dev/null || true)"
tmpstate="$(mktemp "${TMPDIR:-/tmp}/claude-agents.XXXXXX")"

c_work=$'\033[36m'
c_done=$'\033[32m'
c_fresh=$'\033[1;92m'
c_ask=$'\033[1;35m'
c_block=$'\033[1;31m'
c_loc=$'\033[33m'
c_dim=$'\033[2;37m'
c_rst=$'\033[0m'

human() {
  local s=$1
  if [ "$s" -lt 60 ]; then printf '%ss' "$s"
  elif [ "$s" -lt 3600 ]; then printf '%sm' "$((s / 60))"
  else printf '%sh' "$((s / 3600))"
  fi
}

fmt=$'#{pane_id}\x1f#{session_name}:#{window_index}.#{pane_index}\x1f#{pane_current_command}\x1f#{pane_current_path}\x1f#{@claude_state}\x1f#{pane_title}\x1f#{pane_pid}\x1f#{@agent_kind}\x1f#{@claude_last}'

{
  tmux list-panes -a -F "$fmt" 2>/dev/null | agent_unescape_us | sort -t $'\x1f' -k2,2 |
    while IFS=$'\x1f' read -r id loc cmd path state title pid kind last; do
      agent_is_pane "$cmd" "$state" "$kind" || continue
      agent_id_for_pane "$cmd" "$kind"
      aid="$AGENT_RESOLVED_ID"

      case "$state" in
        working | asking | blocked | done) status="$state" ;;
        *)
          agent_infer_state "$aid" "$pid" "$title"
          status="$AGENT_INFERRED_STATE"
          ;;
      esac

      agent_strip_title "$aid" "$title"
      summary="$AGENT_STRIPPED_TITLE"
      [[ -n "$summary" ]] || summary="${last:-$title}"

      pline="$(printf '%s\n' "$prev" | awk -F'\t' -v p="$id" '$1 == p {print $2"\t"$3; exit}')"
      pstatus="${pline%%$'\t'*}"
      psince="${pline#*$'\t'}"
      if [ "$pstatus" = "$status" ] && [ -n "$psince" ]; then
        since="$psince"
      else
        since="$now"
        if [ "$pstatus" = working ] && [ "$status" = done ] && [ "$NOTIFY" = 1 ]; then
          notify-send -a "${aid:-agent}" -i utilities-terminal \
            "✳ $(agent_label "$aid") finished · $loc" "$summary" >/dev/null 2>&1 &
        fi
      fi
      printf '%s\t%s\t%s\n' "$id" "$status" "$since" >>"$tmpstate"

      age=$((now - since))
      case "$status" in
        asking) prio=0; icon="?"; col="$c_ask"; label="asking $(human "$age")" ;;
        blocked) prio=0; icon="!"; col="$c_block"; label="blocked $(human "$age")" ;;
        working) prio=1; icon="●"; col="$c_work"; label="working $(human "$age")" ;;
        *)
          prio=2; icon="✓"
          if [ "$age" -lt 20 ]; then
            col="$c_fresh"; label="done $(human "$age")"
          else
            col="$c_done"; label="idle $(human "$age")"
          fi
          ;;
      esac

      badge="$(agent_badge "$aid")"
      printf '%s\t%s\t%s%s %-13s%s %s%-2s%s %s%-8s%s  %s  %s[%s]%s\n' \
        "$prio" \
        "$id" \
        "$col" "$icon" "$label" "$c_rst" \
        "$c_dim" "$badge" "$c_rst" \
        "$c_loc" "$loc" "$c_rst" \
        "$summary" \
        "$c_dim" "$(basename "$path")" "$c_rst"
    done
} | sort -s -t $'\t' -k1,1n | cut -f2-

mv -f "$tmpstate" "$STATE" 2>/dev/null || rm -f "$tmpstate" 2>/dev/null || true
