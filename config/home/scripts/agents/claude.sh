#!/usr/bin/env bash

AGENT_ID="claude"
AGENT_LABEL="Claude"
AGENT_BADGE="CC"
AGENT_COMMS="claude"
AGENT_CONTINUE_CMD="claude --continue || claude"
AGENT_LAUNCH_CMD="claude"

agent_claude_infer_state() {
  local pid="$1" title="$2" code
  agent_base_infer_state claude "$pid" "$title"
  if [[ "$AGENT_INFERRED_STATE" == "working" ]]; then
    return 0
  fi
  printf -v code '%d' "'${title:0:1}" 2>/dev/null || code=0
  if ((code >= 0x2800 && code <= 0x28ff)); then
    AGENT_INFERRED_STATE="working"
  fi
}

agent_claude_strip_title() {
  local title="$1" stripped
  stripped="${title#* }"
  if [[ "$stripped" != "$title" && "${title%% *}" != "" ]]; then
    agent_base_strip_title "$stripped"
  else
    agent_base_strip_title "$title"
  fi
}

agent_register
