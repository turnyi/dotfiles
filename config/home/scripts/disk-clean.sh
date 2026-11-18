#!/usr/bin/env bash
set -euo pipefail

readonly WORKTREE_ROOTS=(
  "$HOME/Projects/Centinel/centinel-v2-worktrees"
  "$HOME/centinel-worktrees"
  "$HOME/Projects/expense-tracker-worktrees"
  "$HOME/optitask-worktrees"
)
readonly BUILD_DIRS=(dist .next .turbo coverage test-results playwright-report)
readonly IDLE_DAYS="${DISK_CLEAN_IDLE_DAYS:-2}"
readonly ALERT_PERCENT="${DISK_CLEAN_ALERT_PERCENT:-85}"
readonly COMPILE_CACHE="/tmp/node-compile-cache"
readonly COMPILE_CACHE_DAYS=1

DRY_RUN=0
case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  *)
    echo "usage: disk-clean.sh [--dry-run]" >&2
    exit 1
    ;;
esac

TOTAL_KB=0
ACTIVE_CWDS=""

available_kb() {
  df --output=avail -k "$1" | tail -1 | tr -d " "
}

human() {
  local kb="$1"
  [[ "$kb" -lt 0 ]] && kb=0
  numfmt --to=iec --from-unit=1024 "$kb"
}

report() {
  printf "%-16s %s\n" "$1" "$2"
}

record() {
  TOTAL_KB=$((TOTAL_KB + $2))
  report "$1" "$(human "$2")${3:+ ($3)}"
}

size_kb() {
  local total
  total="$(du -sck --files0-from=- 2>/dev/null | tail -1 | cut -f1)"
  echo "${total:-0}"
}

is_in_use() {
  grep -qxF -- "$1" <<<"$ACTIVE_CWDS" || grep -qF -- "$1/" <<<"$ACTIVE_CWDS"
}

is_recent() {
  local git_dir
  git_dir="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 0
  [[ -n "$(find "$git_dir/index" "$git_dir/HEAD" -mtime "-$IDLE_DAYS" 2>/dev/null)" ]]
}

build_output_of() {
  local worktree="$1" names=() name
  for name in "${BUILD_DIRS[@]}"; do
    names+=(-o -name "$name")
  done
  (
    cd "$worktree"
    find . -name node_modules -prune -o \
      \( -type d \( "${names[@]:1}" \) -prune -o -type f -name "*.tsbuildinfo" \) -print0 |
      git check-ignore -z --stdin 2>/dev/null || true
  )
}

clean_worktree() {
  local worktree="$1" list kb
  list="$(mktemp)"
  build_output_of "$worktree" >"$list"
  kb="$(cd "$worktree" && size_kb <"$list")"
  if [[ "$kb" -gt 0 ]]; then
    [[ "$DRY_RUN" == 1 ]] && report "  would clean" "$(human "$kb") $worktree"
    [[ "$DRY_RUN" == 1 ]] || (cd "$worktree" && xargs -0 -r rm -rf -- <"$list")
  fi
  rm -f "$list"
  WORKTREE_KB=$((WORKTREE_KB + kb))
}

clean_build_output() {
  local root worktree cleaned=0 skipped=0
  WORKTREE_KB=0
  ACTIVE_CWDS="$(readlink /proc/[0-9]*/cwd 2>/dev/null | sort -u || true)"
  for root in "${WORKTREE_ROOTS[@]}"; do
    [[ -d "$root" ]] || continue
    for worktree in "$root"/*/; do
      worktree="${worktree%/}"
      [[ -e "$worktree/.git" ]] || continue
      if is_in_use "$worktree" || is_recent "$worktree"; then
        skipped=$((skipped + 1))
        continue
      fi
      clean_worktree "$worktree"
      cleaned=$((cleaned + 1))
    done
  done
  record "build output" "$WORKTREE_KB" "$cleaned idle worktrees, $skipped in use or touched in ${IDLE_DAYS}d"
}

clean_docker() {
  local before
  if ! command -v docker >/dev/null || ! docker info >/dev/null 2>&1; then
    report "docker" "skipped: daemon not reachable"
    return 0
  fi
  if [[ "$DRY_RUN" == 1 ]]; then
    report "docker" "would prune $(docker images -f dangling=true -q | wc -l) dangling images and build cache older than 24h"
    return 0
  fi
  before="$(available_kb /)"
  docker image prune -f >/dev/null
  docker builder prune -f --filter until=24h >/dev/null 2>&1 || true
  record "docker" "$(($(available_kb /) - before))"
}

clean_pnpm_store() {
  local before output
  if ! command -v pnpm >/dev/null; then
    report "pnpm store" "skipped: pnpm not found"
    return 0
  fi
  if pgrep -f "pnpm(\.c?js)? .*(install|add|update|dlx)" >/dev/null; then
    report "pnpm store" "skipped: an install is running"
    return 0
  fi
  if [[ "$DRY_RUN" == 1 ]]; then
    report "pnpm store" "would prune unreferenced packages"
    return 0
  fi
  before="$(available_kb /)"
  output="$(cd "$HOME" && pnpm store prune 2>&1)" || {
    report "pnpm store" "prune failed: $(tr -s "[:space:]" " " <<<"$output" | grep -o "Failed.*" | cut -c1-220)"
    return 0
  }
  record "pnpm store" "$(($(available_kb /) - before))"
}

clean_compile_cache() {
  local kb
  [[ -d "$COMPILE_CACHE" ]] || return 0
  kb="$(find "$COMPILE_CACHE" -type f -mtime "+$COMPILE_CACHE_DAYS" -print0 | size_kb)"
  if [[ "$DRY_RUN" == 0 ]]; then
    find "$COMPILE_CACHE" -type f -mtime "+$COMPILE_CACHE_DAYS" -delete
    find "$COMPILE_CACHE" -mindepth 1 -type d -empty -delete
  fi
  report "compile cache" "$(human "$kb") of /tmp"
}

alert_if_full() {
  local percent
  percent="$(df --output=pcent / | tail -1 | tr -dc "0-9")"
  report "disk" "${percent}% used, $(human "$(available_kb /)") free"
  [[ "$percent" -ge "$ALERT_PERCENT" ]] || return 0
  command -v notify-send >/dev/null || return 0
  notify-send -u critical "Disk ${percent}% full" \
    "disk-clean freed $(human "$TOTAL_KB") and / is still above ${ALERT_PERCENT}%." || true
}

[[ "$DRY_RUN" == 1 ]] && echo "dry run: nothing is deleted"
clean_build_output
clean_docker
clean_pnpm_store
clean_compile_cache
report "freed" "$(human "$TOTAL_KB")"
alert_if_full
