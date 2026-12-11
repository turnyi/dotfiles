#!/usr/bin/env bash

AGENT_ID="opencode"
AGENT_LABEL="OpenCode"
AGENT_BADGE="OC"
AGENT_COMMS="opencode"
AGENT_CONTINUE_CMD="opencode --continue || opencode"
AGENT_LAUNCH_CMD="opencode"

agent_opencode_strip_title() {
  local title="$1"
  title="${title#OC | }"
  agent_base_strip_title "$title"
}

agent_register
