#!/usr/bin/env bash
# Best-effort refresh-rate toggle - equivalent of Minisforum Space's
# changeDisplayFrequency(). Toggles the focused monitor between two
# configured rates (defaults 60/90 Hz). Display naming/modes vary enough
# across setups that this is explicitly "best effort" - verify it against
# `hyprctl monitors` on the target machine and adjust if needed.
set -uo pipefail

low="${1:-60}"
high="${2:-90}"

command -v hyprctl >/dev/null 2>&1 || { echo "error: hyprctl not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "error: jq not found (pacman -S jq)" >&2; exit 1; }

mon_json=$(hyprctl monitors -j 2>/dev/null) || { echo "error: hyprctl monitors failed" >&2; exit 1; }

name=$(echo "$mon_json" | jq -r '.[0].name // ""')
width=$(echo "$mon_json" | jq -r '.[0].width // 0')
height=$(echo "$mon_json" | jq -r '.[0].height // 0')
current=$(echo "$mon_json" | jq -r '(.[0].refreshRate // 0) | floor')

if [ -z "$name" ] || [ "$width" = "0" ]; then
  echo "error: could not read monitor geometry from hyprctl" >&2
  exit 1
fi

target="$high"
if [ "$current" -ge "$high" ]; then
  target="$low"
fi

hyprctl keyword monitor "${name},${width}x${height}@${target},auto,auto" >/dev/null
echo "$target"
