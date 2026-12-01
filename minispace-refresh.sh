#!/usr/bin/env bash
# Sets the focused monitor to a specific refresh rate - equivalent of
# Minisforum Space's changeDisplayFrequency(). Called automatically by
# minispace-mode.sh whenever a profile defines a maxHz, and callable
# directly.
#
# Only the refresh rate changes: the monitor's current resolution, position,
# scale and rotation are read back from hyprctl and passed through unchanged,
# so switching profiles never undoes the user's display scaling.
#
# Hyprland with a Lua config (current Omarchy) rejects `hyprctl keyword`
# ("keyword can't work with non-legacy parsers") while still exiting 0, so
# this uses `hyprctl eval` with hl.monitor() and falls back to `keyword` only
# for legacy hyprlang configs.
set -uo pipefail

usage() { echo "usage: $0 set <hz>" >&2; exit 1; }

cmd="${1:-}"
[ "$cmd" = "set" ] || usage
target="${2:-}"
[[ "$target" =~ ^[0-9]+(\.[0-9]+)?$ ]] || usage

command -v hyprctl >/dev/null 2>&1 || { echo "error: hyprctl not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "error: jq not found (pacman -S jq)" >&2; exit 1; }

mon_json=$(hyprctl monitors -j 2>/dev/null) || { echo "error: hyprctl monitors failed" >&2; exit 1; }

# Prefer the focused monitor; fall back to the first one.
mon=$(echo "$mon_json" | jq -c '(map(select(.focused == true)) + .)[0] // empty')
if [ -z "$mon" ]; then
  echo "error: no monitors reported by hyprctl" >&2
  exit 1
fi

name=$(echo "$mon" | jq -r '.name // ""')
width=$(echo "$mon" | jq -r '.width // 0')
height=$(echo "$mon" | jq -r '.height // 0')
x=$(echo "$mon" | jq -r '.x // 0')
y=$(echo "$mon" | jq -r '.y // 0')
scale=$(echo "$mon" | jq -r '.scale // 1')
transform=$(echo "$mon" | jq -r '.transform // 0')

if [[ ! "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || [ "$width" = "0" ]; then
  echo "error: could not read monitor geometry from hyprctl" >&2
  exit 1
fi

# Only request a mode the panel actually advertises, so an unsupported Hz
# (e.g. 90 on a 60/165-only panel) fails loudly instead of being silently
# coerced by Hyprland.
if ! echo "$mon" | jq -e --arg w "$width" --arg h "$height" --argjson hz "$target" '
    (.availableModes // []) | any(
      capture("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9.]+)Hz$")
      | .w == $w and .h == $h and ((.r | tonumber) - $hz | fabs) < 0.5
    )' >/dev/null; then
  echo "error: ${name} has no ${width}x${height}@${target}Hz mode" >&2
  exit 1
fi

lua="hl.monitor({ output = \"${name}\", mode = \"${width}x${height}@${target}\", position = \"${x}x${y}\", scale = ${scale}, transform = ${transform} })"
out=$(hyprctl eval "$lua" 2>&1)

if [ "$out" != "ok" ]; then
  # Legacy hyprlang config: eval is unavailable, keyword still works.
  spec="${name},${width}x${height}@${target},${x}x${y},${scale},transform,${transform}"
  out=$(hyprctl keyword monitor "$spec" 2>&1)
  if [ "$out" != "ok" ]; then
    echo "error: hyprctl refused the monitor change: $out" >&2
    exit 1
  fi
fi

echo "$target"
