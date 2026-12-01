#!/usr/bin/env bash
# gh-deploys.sh — status-right segment with the live GitHub Actions deploys.
#
#   󰑮 app staging 3m   󰑮 v2 develop 12m   󰗠 web prod backend   ✗ app prod   󰜺 v2 develop
#
# Every chip ends in a two-space gap, so status-right can butt segments
# together without leaving a hole when this one is empty.
#
# One chip per deploy (repo + environment) that is queued/running, plus any
# that finished in the last RECENT_SECS so the outcome is seen even when the
# deploy ended while looking elsewhere; when one deploy has several runs in
# that window only the newest counts. Empty when nothing is happening.
#
#   gh-deploys.sh [WIDTH]   under COMPACT_WIDTH columns a chip is only its
#                           glyph + repo alias, so narrow clients keep room
#                           for the window tabs.
#
# The runs API costs ~0.5s per repo and the status line redraws every 5s, so
# the fetch runs detached and only the cached result is rendered here. A
# missing/unauthenticated `gh` or no network just leaves the segment blank.
set -uo pipefail

REPOS=(
  "Centinel-Finance/centinel-app app"
  "Centinel-Finance/centinel-v2 v2"
  "Opti-Task/Web web"
)
REFRESH_SECS=20
RECENT_SECS=600
COMPACT_WIDTH=120

CACHE_DIR="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/gh-deploys"
CACHE="$CACHE_DIR/runs.tsv"
LOCK="$CACHE_DIR/lock"

DIM="brightblack"
BLUE="blue"
YELLOW="yellow"
RED="red"
GREEN="green"

ICON_RUN=$'\U000f0470'
ICON_QUEUE=$'\U000f0150'
ICON_OK=$'\U000f05e0'
ICON_FAIL=$'✗'
ICON_CANCEL=$'\U000f073a'

fetch() {
  local now out="" repo alias
  now=$(date -u +%s)
  for entry in "${REPOS[@]}"; do
    read -r repo alias <<<"$entry"
    out+=$(timeout 15 gh api "repos/$repo/actions/runs?per_page=20" 2>/dev/null |
      jq -r --arg alias "$alias" --argjson now "$now" --argjson recent "$RECENT_SECS" '
        def ts: fromdateiso8601;
        def env_label:
          (.name
            | ascii_downcase
            | gsub("[^a-z0-9 ]"; "")
            | gsub("\\bdeploy\\b"; "")
            | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ")) as $w
          | if $w != "" then $w
            elif .head_branch == "main" then "prod"
            else .head_branch end;
        .workflow_runs[]
        | select(.path | test("^\\.github/workflows/deploy"))
        | select(.status != "completed" or (($now - (.updated_at | ts)) < $recent))
        | [ .status, (.conclusion // "-"), $alias, env_label, (.created_at | ts) ]
        | @tsv')
    out+=$'\n'
  done
  printf '%s' "$out" | sed '/^$/d' >"$CACHE.tmp" && mv -f "$CACHE.tmp" "$CACHE"
}

# GNU stat on Linux, BSD stat on macOS.
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }

mkdir -p "$CACHE_DIR"
if [ "${1:-}" = "--fetch" ]; then
  # flock is Linux only; mkdir is the portable atomic lock, and a lock older
  # than a minute is a fetch that died holding it.
  if ! mkdir "$LOCK.d" 2>/dev/null; then
    (($(date +%s) - $(mtime "$LOCK.d") < 60)) && exit 0
  fi
  trap 'rmdir "$LOCK.d" 2>/dev/null' EXIT
  fetch
  exit 0
fi

command -v gh >/dev/null 2>&1 || exit 0
if [ ! -f "$CACHE" ] || [ "$(($(date +%s) - $(mtime "$CACHE")))" -ge "$REFRESH_SECS" ]; then
  ("$0" --fetch >/dev/null 2>&1 </dev/null &)
fi
[ -s "$CACHE" ] || exit 0

compact=""
[[ ${1:-} =~ ^[0-9]+$ ]] && (($1 < COMPACT_WIDTH)) && compact=1

now=$(date -u +%s)
out=""
seen=" "
# Newest run first, so a deploy's older runs are the ones skipped.
while IFS=$'\t' read -r status conclusion alias env started; do
  [ -n "$status" ] || continue
  [[ $seen == *" $alias/$env "* ]] && continue
  seen+="$alias/$env "
  label="$alias $env"
  [ -n "$compact" ] && label=$alias
  # Only the glyph carries colour; the label stays dim unless the deploy failed.
  case "$status" in
    in_progress)
      mins=$(((now - started) / 60))
      [ -n "$compact" ] || label+=" ${mins}m"
      out+="#[fg=$BLUE]$ICON_RUN #[fg=$DIM]$label#[fg=default]  "
      ;;
    completed)
      case "$conclusion" in
        success) out+="#[fg=$GREEN]$ICON_OK #[fg=$DIM]$label#[fg=default]  " ;;
        cancelled | skipped) out+="#[fg=$DIM]$ICON_CANCEL $label#[fg=default]  " ;;
        *) out+="#[fg=$RED,bold]$ICON_FAIL $label#[fg=default,nobold]  " ;;
      esac
      ;;
    *)
      out+="#[fg=$YELLOW]$ICON_QUEUE #[fg=$DIM]$label#[fg=default]  "
      ;;
  esac
done < <(sort -t $'\t' -k5,5nr "$CACHE")
printf '%s' "$out"
