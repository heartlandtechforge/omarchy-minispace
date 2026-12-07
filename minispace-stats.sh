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

# --- CPU temperature: k10temp/zenpower (AMD), else coretemp's package sensor
# (Intel), else the ACPI thermal zone. Never "whichever sensor comes first":
# on a desktop that is often an SSD. ---
hwmon_temp() {  # hwmon_temp <chip-name-regex> [label-regex]
  local hw input t
  for hw in /sys/class/hwmon/hwmon*; do
    [[ "$(cat "$hw/name" 2>/dev/null)" =~ ^($1)$ ]] || continue
    for input in "$hw"/temp*_input; do
      if [ -n "${2:-}" ]; then
        [[ "$(cat "${input%_input}_label" 2>/dev/null)" =~ $2 ]] || continue
      fi
      t=$(cat "$input" 2>/dev/null) || continue
      [[ "$t" =~ ^[0-9]+$ ]] && { echo $((t / 1000)); return 0; }
    done
  done
  return 1
}
temp=$(hwmon_temp 'k10temp|zenpower') \
  || temp=$(hwmon_temp coretemp '^Package id ') \
  || temp=$(hwmon_temp acpitz) \
  || temp=""
emit cpu_temp_c "${temp:-}"

# --- Every hwmon temperature, as "Label:celsius" pairs joined by commas,
# in a stable order (CPU, GPU, SSD, Wi-Fi, System, Memory, Network, then
# anything else). Intel per-core sensors are left out: the package one covers
# them, and they would push other sensors past the panel's cap.
# Known chips get friendly names; others show their hwmon name/label, so
# other machines list whatever sensors they have. ---
temps=""
add_temp() {  # add_temp <order> <label> <millidegrees>
  local label="${2//[,:]/ }"
  temps+="$1"$'\t'"${label}:$(awk -v m="$3" 'BEGIN { printf "%.1f", m / 1000 }')"$'\n'
}
for hw in /sys/class/hwmon/hwmon*; do
  [ -r "$hw/name" ] || continue
  chip=$(cat "$hw/name" 2>/dev/null)
  for input in "$hw"/temp*_input; do
    [ -r "$input" ] || continue
    milli=$(cat "$input" 2>/dev/null) || continue
    [[ "$milli" =~ ^-?[0-9]+$ ]] || continue
    sensor=$(cat "${input%_input}_label" 2>/dev/null || echo "")
    case "$chip" in
      k10temp|zenpower) add_temp 1 "CPU${sensor:+ $sensor}" "$milli" ;;
      coretemp)         [[ "$sensor" =~ ^Package\ id\ ([0-9]+)$ ]] || continue
                        socket="${BASH_REMATCH[1]}"
                        [ "$socket" = "0" ] && socket=""
                        add_temp 1 "CPU${socket:+ $socket}" "$milli" ;;
      amdgpu)           add_temp 2 "GPU${sensor:+ $sensor}" "$milli" ;;
      nvme)             [ "$sensor" = "Composite" ] && sensor=""
                        add_temp 3 "SSD${sensor:+ $sensor}" "$milli" ;;
      iwlwifi*)         add_temp 4 "Wi-Fi" "$milli" ;;
      acpitz)           add_temp 5 "System" "$milli" ;;
      spd5118)          add_temp 7 "Memory" "$milli" ;;
      r8169*)           add_temp 8 "Network" "$milli" ;;
      *)                add_temp 9 "${chip}${sensor:+ $sensor}" "$milli" ;;
    esac
  done
done
# Battery temperature isn't in hwmon on the V3; minispace-fand reads it from
# the EC and publishes it. Ignored if missing or stale.
bt_file=/run/minispace/battery_temp
if [ -r "$bt_file" ] && [ $(( $(date +%s) - $(stat -c %Y "$bt_file" 2>/dev/null || echo 0) )) -le 10 ]; then
  bt=$(head -c 16 "$bt_file" 2>/dev/null | tr -cd '0-9.')
  if [[ "$bt" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    add_temp 6 "Battery" "$(awk -v c="$bt" 'BEGIN { printf "%d", c * 1000 }')"
  fi
fi
emit temps "$(printf '%s' "$temps" | sort -s -t$'\t' -k1,1n | cut -f2 | paste -sd, -)"

# --- Whether this board can use the fan service at all (same exact match as
# SUPPORTED in fan/minispace-fand.py), so the panel only offers it there ---
if [ "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)" = "Micro Computer (HK) Tech Limited" ] \
    && [ "$(cat /sys/class/dmi/id/product_name 2>/dev/null)" = "V3" ]; then
  emit fan_supported 1
fi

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

# --- Brightness (backlights only: without "-c backlight", brightnessctl falls
# back to a keyboard LED on machines that have no backlight) ---
if command -v brightnessctl >/dev/null 2>&1; then
  pct=$(brightnessctl -c backlight -m 2>/dev/null | head -n1 | awk -F, '{gsub("%","",$4); print $4}')
  emit brightness_percent "${pct:-}"
fi

# --- Device identity (same info Minisforum Space shows under "About") ---
emit product_name "$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo "")"
emit bios_version "$(cat /sys/class/dmi/id/bios_version 2>/dev/null || echo "")"

# --- Current power mode, set by minispace-mode.sh ---
state_file="$HOME/.local/state/minispace/mode"
emit mode "$( [ -f "$state_file" ] && cat "$state_file" 2>/dev/null || echo balanced )"

# --- Display refresh rate (focused monitor) and the rates the switcher can
# set on it, e.g. "60,90,120,165" on the V3 panel (see displays.json) ---
if command -v hyprctl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  emit refresh_hz "$(hyprctl monitors -j 2>/dev/null | jq -r '((map(select(.focused == true)) + .)[0].refreshRate // empty) | round' 2>/dev/null)"
  emit refresh_modes "$("$(dirname "${BASH_SOURCE[0]}")/minispace-refresh.sh" list 2>/dev/null)"
fi

# --- Load / uptime ---
read -r l1 l5 l15 _ < /proc/loadavg
emit load1 "$l1"
emit load5 "$l5"
emit load15 "$l15"
emit uptime_sec "$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
