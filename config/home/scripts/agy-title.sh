#!/usr/bin/env bash
set -u

in="$(cat)"
title="$(printf '%s' "$in" | jq -r '.conversation_title // empty' 2>/dev/null | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' | head -c 56)"
if [[ -z "$title" ]]; then
  dir="$(printf '%s' "$in" | jq -r '.workspace.current_dir // .cwd // empty' 2>/dev/null)"
  title="$(basename "${dir:-$PWD}")"
fi
printf 'AG | %s' "$title"
