#!/usr/bin/env bash
# Sets the focused monitor to a specific refresh rate - equivalent of
# Minisforum Space's changeDisplayFrequency(). Called automatically by
# minispace-mode.sh whenever a profile defines a maxHz, and callable
# directly. Best-effort: assumes a single/focused monitor - display naming
# and supported modes vary enough across setups that this is worth checking
# against `hyprctl monitors` on the target machine.
set -uo pipefail

usage() { echo "usage: $0 set <hz>" >&2; exit 1; }

cmd="${1:-}"
[ "$cmd" = "set" ] || usage
target="${2:-}"
[ -n "$target" ] || usage

command -v hyprctl >/dev/null 2>&1 || { echo "error: hyprctl not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "error: jq not found (pacman -S jq)" >&2; exit 1; }

mon_json=$(hyprctl monitors -j 2>/dev/null) || { echo "error: hyprctl monitors failed" >&2; exit 1; }

name=$(echo "$mon_json" | jq -r '.[0].name // ""')
width=$(echo "$mon_json" | jq -r '.[0].width // 0')
height=$(echo "$mon_json" | jq -r '.[0].height // 0')

if [ -z "$name" ] || [ "$width" = "0" ]; then
  echo "error: could not read monitor geometry from hyprctl" >&2
  exit 1
fi

hyprctl keyword monitor "${name},${width}x${height}@${target},auto,auto" >/dev/null
echo "$target"
