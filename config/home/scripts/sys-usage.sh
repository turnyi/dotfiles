#!/usr/bin/env bash
# Emit the tmux status-right system groups: CPU usage, GPU usage and RAM, on
# Linux and macOS. A group's temp and fan only appear once its temp reaches
# HOT_TEMP. Temps and fans come from thermals.sh --values (Linux only).
#
# Each icon keeps its own colour; the value rests in plain white and only turns
# yellow / red once it crosses WARN_PCT / HIGH_PCT, so the numbers only catch
# the eye when something is actually wrong. RAM goes red well before
# earlyoom's 5% free floor on Linux.
#
# Colours are the terminal's own ANSI names, so the bar follows whatever kitty
# theme each machine runs instead of hard-coding one palette. The output ends
# in a two-space gap, like the other status-right segments.
#
# Linux: CPU% is averaged over the gap between calls (tmux status-interval)
# using a stateful /proc/stat delta, so there is no blocking sample on the
# common path. RAM is MemTotal - MemAvailable.
# macOS: CPU% is the summed ps %cpu over the core count, RAM is the
# active + wired + compressed pages from vm_stat (what Activity Monitor calls
# "memory used").
set -euo pipefail

STATE_FILE="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tmux-sys-usage-cpu.state"

COLOR_DIM="brightblack"
COLOR_TEXT="white"
COLOR_CPU="blue"
COLOR_GPU="cyan"
COLOR_RAM="green"
COLOR_WARN="yellow"
COLOR_HIGH="red"
WARN_PCT=70
HIGH_PCT=88
HOT_TEMP=70
ICON_CPU="󰍛"
ICON_RAM="󰘚"
ICON_GPU="󰢮"
ICON_FAN="󰈐"
ICON_DISK="󰋊"
DISK_WARN_PCT=90
DISK_HIGH_PCT=95

pct_color() {
  local pct="$1"
  if ((pct >= HIGH_PCT)); then
    printf '%s' "$COLOR_HIGH"
  elif ((pct >= WARN_PCT)); then
    printf '%s' "$COLOR_WARN"
  else
    printf '%s' "$COLOR_TEXT"
  fi
}

temp_color() {
  local t="$1"
  if ((t >= 85)); then
    printf '%s' "$COLOR_HIGH"
  else
    printf '%s' "$COLOR_WARN"
  fi
}

cpu_snapshot() {
  # Print "total idle" jiffies from the aggregate cpu line of /proc/stat.
  local cpu user nice system idle iowait irq softirq steal rest
  read -r cpu user nice system idle iowait irq softirq steal rest </proc/stat
  printf '%s %s\n' \
    "$((user + nice + system + idle + iowait + irq + softirq + steal))" \
    "$((idle + iowait))"
}

linux_cpu() {
  local cur_total cur_idle prev_total="" prev_idle="" delta_total delta_idle
  read -r cur_total cur_idle < <(cpu_snapshot)
  # Several tmux clients run this concurrently, and a run killed mid-write once
  # left the file empty — a failed read here aborted the whole segment.
  [[ -r "$STATE_FILE" ]] && read -r prev_total prev_idle <"$STATE_FILE" || true
  if ! [[ $prev_total =~ ^[0-9]+$ && $prev_idle =~ ^[0-9]+$ ]]; then
    # No history yet: take one short sample so the first render is meaningful.
    prev_total="$cur_total"
    prev_idle="$cur_idle"
    sleep 0.2
    read -r cur_total cur_idle < <(cpu_snapshot)
  fi
  printf '%s %s\n' "$cur_total" "$cur_idle" >"$STATE_FILE.$$"
  mv -f "$STATE_FILE.$$" "$STATE_FILE"
  delta_total=$((cur_total - prev_total))
  delta_idle=$((cur_idle - prev_idle))
  if ((delta_total > 0)); then
    printf '%d' $(((100 * (delta_total - delta_idle)) / delta_total))
  else
    printf '0'
  fi
}

# Prints "pct used_tenths_gib total_gib".
linux_ram() {
  awk '/^MemTotal:/ {t = $2} /^MemAvailable:/ {a = $2}
       END { printf "%d %d %d\n", (100 * (t - a)) / t, (10 * (t - a)) / 1048576, (t + 524288) / 1048576 }' \
    /proc/meminfo
}

# Core count and installed memory never change, so read them once per boot.
mac_static() {
  local cache="${TMPDIR:-/tmp}/tmux-sys-usage-static"
  if ! read -r mac_cores mac_mem 2>/dev/null <"$cache" || [ -z "${mac_mem:-}" ]; then
    mac_cores=$(sysctl -n hw.ncpu)
    mac_mem=$(sysctl -n hw.memsize)
    printf '%s %s\n' "$mac_cores" "$mac_mem" >"$cache"
  fi
}

mac_cpu() {
  local cores=$mac_cores
  ps -A -o %cpu= | awk -v n="$cores" '{ s += $1 } END { p = s / n; if (p > 100) p = 100; printf "%d", p }'
}

mac_ram() {
  local total=$mac_mem
  vm_stat | awk -v total="$total" '
    /page size of/ { page = $8 }
    /^Pages active/ { act = $3 }
    /^Pages wired down/ { wired = $4 }
    /^Pages occupied by compressor/ { comp = $5 }
    END {
      used = (act + wired + comp) * page
      printf "%d %d %d\n", 100 * used / total, 10 * used / 1073741824, total / 1073741824
    }'
}

# --disk: the home filesystem, only once it is DISK_WARN_PCT full. It lives
# apart from the main groups because it must show at any terminal width. On
# macOS $HOME sits on the Data volume, which is where the space actually goes
# (/ is the sealed system snapshot).
if [[ ${1:-} == --disk ]]; then
  read -r disk_pct disk_free < <(df -Pk "$HOME" | awk 'NR == 2 { sub(/%/, "", $5); printf "%d %d\n", $5, $4 / 1048576 }')
  ((disk_pct >= DISK_WARN_PCT)) || exit 0
  color=$COLOR_WARN
  ((disk_pct >= DISK_HIGH_PCT)) && color=$COLOR_HIGH
  printf '#[fg=%s]%s %s%% #[fg=%s]%sG free#[fg=default]  ' "$color" "$ICON_DISK" "$disk_pct" "$COLOR_DIM" "$disk_free"
  exit 0
fi

cpu_temp="-" cpu_fan="-" gpu_temp="-" gpu_fan="-" gpu_util="-"
case "$(uname -s)" in
  Darwin)
    mac_static
    cpu=$(mac_cpu)
    read -r ram_pct ram_tenths ram_total < <(mac_ram)
    ;;
  *)
    cpu=$(linux_cpu)
    read -r ram_pct ram_tenths ram_total < <(linux_ram)
    read -r cpu_temp cpu_fan gpu_temp gpu_fan gpu_util < <(
      "$(dirname "$0")/thermals.sh" --values 2>/dev/null || echo "- - - - -"
    )
    ;;
esac

cpu_group="#[fg=$COLOR_CPU]$ICON_CPU #[fg=$(pct_color "$cpu")]${cpu}%"
if [[ $cpu_temp != - ]] && ((cpu_temp >= HOT_TEMP)); then
  cpu_group+=" #[fg=$(temp_color "$cpu_temp")]${cpu_temp}°"
  [[ $cpu_fan != - ]] && cpu_group+=" #[fg=$COLOR_DIM]$ICON_FAN ${cpu_fan}"
fi

gpu_group=""
if [[ $gpu_util != - ]]; then
  gpu_group="#[fg=$COLOR_GPU]$ICON_GPU #[fg=$(pct_color "$gpu_util")]${gpu_util}%"
  if [[ $gpu_temp != - ]] && ((gpu_temp >= HOT_TEMP)); then
    gpu_group+=" #[fg=$(temp_color "$gpu_temp")]${gpu_temp}°"
    [[ $gpu_fan != - ]] && gpu_group+=" #[fg=$COLOR_DIM]$ICON_FAN ${gpu_fan}%"
  fi
fi

ram_group="#[fg=$COLOR_RAM]$ICON_RAM #[fg=$(pct_color "$ram_pct")]$((ram_tenths / 10)).$((ram_tenths % 10))/${ram_total}G"

printf '%s#[fg=default]  ' "$cpu_group"
[[ -n $gpu_group ]] && printf '%s#[fg=default]  ' "$gpu_group"
printf '%s#[fg=default]  ' "$ram_group"
