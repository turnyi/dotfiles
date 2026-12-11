#!/usr/bin/env bash

AGENT_ID="agy"
AGENT_LABEL="Antigravity"
AGENT_BADGE="AG"
AGENT_COMMS="agy antigravity"
AGENT_CONTINUE_CMD="agy --continue || agy"
AGENT_LAUNCH_CMD="agy"

agent_agy_strip_title() {
  local title="$1"
  title="${title#AG | }"
  case "$title" in
    agy | "agy --"* | "antigravity" | "antigravity --"*)
      AGENT_STRIPPED_TITLE=""
      return 0
      ;;
  esac
  agent_base_strip_title "$title"
}

agent_agy_launch_cmd() {
  local prompt="${1:-}"
  if [[ -n "$prompt" ]]; then
    printf 'agy -i %q' "$prompt"
  else
    printf '%s' "$AGENT_CONTINUE_CMD"
  fi
}

agent_register
