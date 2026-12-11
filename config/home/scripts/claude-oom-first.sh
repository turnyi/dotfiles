#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=agent-lib.sh
source "$SCRIPT_DIR/agent-lib.sh"

readonly SESSION_ADJ=0
readonly CHILD_ADJ=1000

mark_children() {
  local pid="$1" child
  for child in $(pgrep -P "$pid" || true); do
    choom -n "$CHILD_ADJ" -p "$child" >/dev/null 2>&1 || true
    mark_children "$child"
  done
}

mark_session() {
  local pid="$1"
  choom -n "$SESSION_ADJ" -p "$pid" >/dev/null 2>&1 || true
  mark_children "$pid"
}

mark_owning_session() {
  local pid="$PPID" comm
  while [[ "$pid" -gt 1 ]]; do
    comm="$(cat "/proc/$pid/comm" 2>/dev/null || true)"
    if agent_is_comm "$comm"; then
      mark_session "$pid"
      return 0
    fi
    pid="$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null || echo 1)"
  done
}

mark_all_sessions() {
  local comm pid
  while IFS= read -r comm; do
    [[ -n "$comm" ]] || continue
    for pid in $(pgrep -x "$comm" || true); do
      mark_session "$pid"
    done
  done < <(agent_all_comms)
}

if [[ "${1:-}" == "--all" ]]; then
  mark_all_sessions
else
  mark_owning_session
fi
