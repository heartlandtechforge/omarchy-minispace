#!/usr/bin/env bash
# Emits "key<TAB>value" lines for the MiniSpace dashboard to parse.
# Mirrors the stats.sh pattern used by other Omarchy system-monitor plugins:
# everything is read straight out of /proc and /sys, no root required for
# reads (only minispace-mode.sh's "set" path needs a privileged step).
set -uo pipefail

emit() { printf '%s\t%s\n' "$1" "$2"; }

# --- CPU usage source (percent is derived in QML from two samples) ---
read -r _ u n s i _rest < /proc/stat
emit cpu_total "$((u + n + s + i))"
emit cpu_idle "$i"

mhz=$(awk -F: '/cpu MHz/ { sum += $2; count++ } END { if (count > 0) printf "%.0f", sum / count }' /proc/cpuinfo 2>/dev/null)
emit cpu_mhz "${mhz:-}"
emit cpu_count "$(nproc 2>/dev/null || echo "")"

# --- Memory ---
emit mem_total_kb "$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null)"
emit mem_avail_kb "$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null)"

# --- Disk (root filesystem) ---
df_line=$(df -k --output=size,used / 2>/dev/null | tail -n1)
emit disk_total_kb "$(echo "$df_line" | awk '{print $1}')"
emit disk_used_kb "$(echo "$df_line" | awk '{print $2}')"

# --- CPU temperature: prefer k10temp/zenpower (AMD), else first hwmon temp ---
temp=""
for hw in /sys/class/hwmon/hwmon*; do
  [ -r "$hw/name" ] || continue
  name=$(cat "$hw/name" 2>/dev/null)
  if [ "$name" = "k10temp" ] || [ "$name" = "zenpower" ]; then
    t=$(cat "$hw/temp1_input" 2>/dev/null || echo "")
    if [ -n "$t" ]; then temp=$((t / 1000)); break; fi
  fi
done
if [ -z "$temp" ]; then
  for f in /sys/class/hwmon/hwmon*/temp1_input; do
    [ -r "$f" ] || continue
    t=$(cat "$f" 2>/dev/null || echo "")
    if [ -n "$t" ]; then temp=$((t / 1000)); break; fi
  done
fi
emit cpu_temp_c "${temp:-}"

# --- Fan RPM ---
# Minisforum boards don't expose the fan through hwmon. On the V3 the
# optional minispace-fand service (fan/, needs a one-time sudo install)
# reads it from the EC and publishes it here; ignore it if stale.
fan=""
fan_file=/run/minispace/fan_rpm
if [ -r "$fan_file" ] && [ $(( $(date +%s) - $(stat -c %Y "$fan_file" 2>/dev/null || echo 0) )) -le 10 ]; then
  v=$(head -c 16 "$fan_file" 2>/dev/null | tr -cd '0-9')
  [ -n "$v" ] && fan="$v"
fi
# Fall back to hwmon for boards that do expose a fan channel.
if [ -z "$fan" ]; then
  for f in /sys/class/hwmon/hwmon*/fan1_input; do
    [ -r "$f" ] || continue
    v=$(cat "$f" 2>/dev/null || echo "")
    if [ -n "$v" ] && [ "$v" != "0" ]; then fan="$v"; break; fi
  done
fi
emit fan_rpm "$fan"
# EC fan/thermal mode (1-3), published by the same service.
ec_mode=""
[ -r /run/minispace/ec_mode ] && ec_mode=$(head -c 4 /run/minispace/ec_mode 2>/dev/null | tr -cd '123')
emit ec_mode "$ec_mode"

# --- Battery (present on the V3 tablet; absent on desktop-form mini PCs) ---
bat_dir=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -n1 || true)
if [ -n "$bat_dir" ]; then
  emit battery_percent "$(cat "$bat_dir/capacity" 2>/dev/null || echo "")"
  emit battery_status "$(cat "$bat_dir/status" 2>/dev/null || echo "")"
fi

# --- Brightness ---
if command -v brightnessctl >/dev/null 2>&1; then
  pct=$(brightnessctl -m 2>/dev/null | awk -F, '{gsub("%","",$4); print $4}')
  emit brightness_percent "${pct:-}"
fi

# --- Device identity (same info Minisforum Space shows under "About") ---
emit product_name "$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo "")"
emit bios_version "$(cat /sys/class/dmi/id/bios_version 2>/dev/null || echo "")"

# --- Current power mode, set by minispace-mode.sh ---
state_file="$HOME/.local/state/minispace/mode"
emit mode "$( [ -f "$state_file" ] && cat "$state_file" 2>/dev/null || echo balanced )"

# --- Display refresh rate (focused monitor) and the rates its current
# resolution supports, e.g. "60,165" on the V3 panel ---
if command -v hyprctl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  hypr_line=$(hyprctl monitors -j 2>/dev/null | jq -r '
    (map(select(.focused == true)) + .)[0] // empty
    | . as $m
    | [ ($m.refreshRate | round | tostring),
        ([ ($m.availableModes // [])[]
           | capture("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9.]+)Hz$")
           | select((.w | tonumber) == $m.width and (.h | tonumber) == $m.height)
           | (.r | tonumber | round) ] | unique | map(tostring) | join(","))
      ] | @tsv' 2>/dev/null)
  emit refresh_hz "$(printf '%s' "$hypr_line" | cut -f1)"
  emit refresh_modes "$(printf '%s' "$hypr_line" | cut -f2)"
fi

# --- Load / uptime ---
read -r l1 l5 l15 _ < /proc/loadavg
emit load1 "$l1"
emit load5 "$l5"
emit load15 "$l15"
emit uptime_sec "$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
